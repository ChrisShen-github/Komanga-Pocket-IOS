import Foundation

@main
struct EPUBNetworkChecks {
    static func main() async throws {
        try await checkScopedRequests()
        if CommandLine.arguments.dropFirst() == ["--official-demo"] {
            try await checkOfficialDemo()
        }
    }

    private static func checkScopedRequests() async throws {
        let server = URL(string: "https://reader.example.test/komga%20books")!
        let bookURL = server.appending(path: "api/v1/books/book-42", directoryHint: .isDirectory)
        let expectedRoot = "https://reader.example.test/komga%20books/api/v1/books/book-42/resource/"
        let scope = PocketProgressScope(server: server, accountID: "fixture-account")
        let capture = Requests()
        let access = KomgaEPUBAccess(scope: scope, bookURL: bookURL) { url, endpoint, range, body in
            await capture.append(url: url, range: range, body: body)
            let result: (Int, String) = switch endpoint {
            case .manifest: (200, "{}")
            case .resource: (206, "partial")
            case .positions: (200, #"{"positions":[{"href":"OEBPS/chapter.xhtml","type":"application/xhtml+xml"}]}"#)
            case .progression where body != nil: (204, "")
            case .progression: (200, #"{"modified":"2026-12-06T10:20:00.123Z","device":{"id":"other","name":"Reader"},"locator":{"href":"OEBPS/chapter.xhtml","type":"application/xhtml+xml","locations":{"progression":0.25}}}"#)
            }
            return (Data(result.1.utf8), HTTPURLResponse(url: url, statusCode: result.0, httpVersion: nil, headerFields: nil)!)
        }

        try expect(access.resourceRoot.absoluteString == expectedRoot, "The reverse-proxy subpath was altered.")
        try expect(access.manifestURL.absoluteString.hasSuffix("/book-42/manifest/epub"), "The manifest URL was malformed.")

        let path = "OEBPS/%E7%AC%AC%201%E7%AB%A0%25.xhtml#toc-1"
        guard let resource = access.resourceURL(for: path) else { throw CheckFailure("Escaped filename was rejected.") }
        try expect(resource.absoluteString == expectedRoot + path, "Escaping or fragment changed when resolving the resource.")
        try expect(access.relativeResource(for: resource) == path, "Resource path did not round trip.")
        try expect(access.resourceURL(for: "OEBPS/what%3F.xhtml") != nil, "An escaped filename question mark was rejected.")
        try expect(access.resourceURL(for: "OEBPS/chapter.xhtml?replace=1") == nil, "A foreign query was allowed.")
        for path in ["/OEBPS/chapter.xhtml", "//other.example.test/a", "OEBPS/../chapter.xhtml",
                     "OEBPS/%2e%2e/chapter.xhtml", "OEBPS/%252e%252e/chapter.xhtml",
                     "OEBPS/%2Fchapter.xhtml", "OEBPS/%5Cchapter.xhtml"] {
            try expect(access.resourceURL(for: path) == nil, "Unsafe relative resource was allowed.")
        }

        let denied = [
            "https://other.example.test/komga%20books/api/v1/books/book-42/resource/chapter.xhtml",
            "https://reader.example.test:444/komga%20books/api/v1/books/book-42/resource/chapter.xhtml",
            "http://reader.example.test/komga%20books/api/v1/books/book-42/resource/chapter.xhtml",
            "https://reader.example.test/api/v1/books/book-42/resource/chapter.xhtml",
            "https://reader.example.test/komga%20books/api/v1/books/book-420/resource/chapter.xhtml",
            "https://reader.example.test/komga%20books/api/v1/books/book-42/resource-other/chapter.xhtml",
            expectedRoot + "chapter.xhtml?outside=1",
        ]
        for url in denied.compactMap(URL.init(string:)) {
            do {
                _ = try await access.data(for: url)
                throw CheckFailure("A URL outside the publication scope was requested.")
            } catch KomgaEPUBError.resourceUnavailable {
                // The network request should be rejected before the transport is called.
            }
        }
        try expect(await capture.records.isEmpty, "Rejected URL unexpectedly called the transport.")

        let (_, ranged) = try await access.data(for: resource, range: "bytes=0-6")
        try expect(ranged.statusCode == 206, "The resource range response was lost.")
        let call = await capture.records.first
        try expect(call?.url.fragment == nil && call?.range == "bytes=0-6", "The range or stripped fragment was incorrect.")

        let positions = try await access.positions()
        try expect(positions.first?.href == "OEBPS/chapter.xhtml", "Positions without optional locator fields could not be read.")
        guard let saved = try await access.progression() else { throw CheckFailure("The saved progress was missing.") }
        try expect(saved.locator.locations.progression == 0.25, "The saved EPUB progress did not decode.")
        try await access.saveProgression(saved)
        guard let body = await capture.records.last?.body,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let locator = json["locator"] as? [String: Any] else {
            throw CheckFailure("A valid EPUB progress update was missing its body.")
        }
        try expect(locator["href"] as? String == "OEBPS/chapter.xhtml", "The progress update used a server URL.")
        try expect(json["modified"] as? String == "2026-12-06T10:20:00.123Z", "The saved timestamp lost precision.")
        print("EPUB local scope, escaping, requests and progress checks passed.")
    }

    private static func checkOfficialDemo() async throws {
        struct Manifest: Decodable {
            struct Link: Decodable { let href: String }
            let readingOrder: [Link]
        }

        let server = URL(string: "https://demo.komga.org")!
        let credentials = ServerCredentials(kind: .password, username: "demo@komga.org", secret: "komga-demo")
        let client = KomgaClient()
        let connected = try await client.connect(address: server.absoluteString, credentials: credentials)
        let scope = PocketProgressScope(server: connected.profile.baseURL, accountID: connected.profile.account.id)
        let book = try await client.downloadChapter(bookID: "0EBEXQ3DRJP69", at: server, credentials: credentials)
        try expect(book.isEPUB && book.usesEPUBReader, "The public EPUB fixture was not recognized as a text book.")

        let access = try client.epubAccess(for: book.id, scope: scope, credentials: credentials, checkActive: {})
        let (json, manifestResponse) = try await access.data(for: access.manifestURL)
        try expect(manifestResponse.mimeType == "application/webpub+json", "The server did not return a WebPub manifest.")
        let manifest = try JSONDecoder().decode(Manifest.self, from: json)
        guard let href = manifest.readingOrder.first?.href, let url = URL(string: href),
              let path = access.relativeResource(for: url) else { throw CheckFailure("First reading order URL was missing or out of scope.") }
        let (resource, response) = try await access.data(for: url)
        try expect(response.mimeType == "application/xhtml+xml" && !resource.isEmpty, "The EPUB chapter was missing.")
        let positions = try await access.positions()
        try expect(positions.first?.href == path, "Komga's first position did not resolve to the requested EPUB chapter.")
        if let progression = try await access.progression() {
            try expect(access.resourceURL(for: progression.locator.href) != nil, "The server's progress location could not be resolved.")
        }
        print("EPUB read-only Komga demo manifest, XHTML chapter, positions and progress passed.")
    }

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw CheckFailure(description) }
    }

    private struct CheckFailure: LocalizedError {
        let errorDescription: String?

        init(_ description: String) { errorDescription = description }
    }

    private actor Requests {
        struct Record: Sendable {
            let url: URL
            let range: String?
            let body: Data?
        }

        private(set) var records: [Record] = []

        func append(url: URL, range: String?, body: Data?) {
            records.append(Record(url: url, range: range, body: body))
        }
    }
}
