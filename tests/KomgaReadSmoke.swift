import Foundation

@main
struct KomgaReadSmoke {
    static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data("Komga read check failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run() async throws {
        guard CommandLine.arguments.dropFirst() == ["--official-demo"] else {
            throw CheckFailure("Run with --official-demo to test Komga's public demo service.")
        }
        let client = KomgaClient()
        let credentials = ServerCredentials(kind: .password, username: "demo@komga.org", secret: "komga-demo")
        let connected = try await check("sign-in and libraries") {
            try await client.connect(address: "https://demo.komga.org", credentials: credentials)
        }
        let address = connected.profile.baseURL
        let libraryNames = Dictionary(connected.libraries.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        print("Komga demo sign-in and libraries: \(libraryNames.count) available")

        let first = try await check("first catalog page") {
            try await client.catalogPage(0, pageSize: 4, at: address, credentials: credentials, libraryNames: libraryNames)
        }
        guard !first.items.isEmpty else { throw CheckFailure("The demo catalog is empty.") }
        print("Komga demo catalog first page: \(first.items.count) series")
        guard let next = first.nextPage else { throw CheckFailure("The demo catalog has no second page.") }
        let second = try await check("second catalog page") {
            try await client.catalogPage(next, pageSize: 4, at: address, credentials: credentials, libraryNames: libraryNames)
        }
        let firstIDs = Set(first.items.map(\.id))
        guard !second.items.isEmpty, second.items.allSatisfy({ !firstIDs.contains($0.id) }) else {
            throw CheckFailure("Catalog pagination returned no additional series or repeated an ID.")
        }
        print("Komga demo catalog second page: \(second.items.count) series")

        let added = try await check("recently added series") {
            try await client.recentSeries(.added, at: address, credentials: credentials, libraryNames: libraryNames)
        }
        let updated = try await check("recently updated series") {
            try await client.recentSeries(.updated, at: address, credentials: credentials, libraryNames: libraryNames)
        }
        let collections = try await check("server collections") {
            try await client.collections(at: address, credentials: credentials)
        }
        if let collection = collections.first {
            _ = try await check("collection series") {
                try await client.collectionSeries(collection.id, at: address, credentials: credentials, libraryNames: libraryNames)
            }
        }
        print("Komga demo discovery: \(added.count) added, \(updated.count) updated, \(collections.count) collections.")

        for item in first.items + second.items {
            let chapters = try await check("chapter list") {
                try await client.chapters(of: item.id, at: address, credentials: credentials)
            }
            guard let book = chapters.first(where: { !$0.isEPUB && $0.pageCount > 0 }) else { continue }
            let cover = try await check("cover image") {
                try await client.cover(seriesID: item.id, at: address, credentials: credentials)
            }
            let page = try await check("page image") {
                try await client.page(1, bookID: book.id, at: address, credentials: credentials)
            }
            guard !cover.isEmpty, case .bytes(let bytes) = page, !bytes.isEmpty else {
                throw CheckFailure("Komga returned an empty cover or page.")
            }
            _ = try await check("book progress") {
                try await client.readProgress(bookID: book.id, at: address, credentials: credentials)
            }
            _ = try await check("in-progress books") {
                try await client.continueReading(at: address, credentials: credentials, libraryNames: libraryNames)
            }
            print("Komga demo cover, chapter list, page image and progress reads passed.")
            return
        }
        throw CheckFailure("No readable book was available among the checked series.")
    }

    private static func check<Value>(_ step: String, operation: () async throws -> Value) async throws -> Value {
        do {
            return try await operation()
        } catch {
            throw CheckFailure("\(step): \(error.localizedDescription)")
        }
    }
}

private struct CheckFailure: LocalizedError {
    let errorDescription: String?

    init(_ description: String) { errorDescription = description }
}
