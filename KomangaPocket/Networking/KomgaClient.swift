import Foundation

struct KomgaClient: Sendable {
    private static let apiSession = ephemeralSession()

    func connect(address: String, credentials: ServerCredentials) async throws -> KomgaConnection {
        try Task.checkCancellation()
        let baseURL = try Self.serverURL(from: address)
        let authentication = try Self.authentication(for: credentials)
        let session = Self.apiSession

        let account: KomgaAccount = try await json(
            "api/v2/users/me", at: baseURL, using: authentication, session: session, target: .identity
        )
        guard !account.id.isEmpty, !account.email.isEmpty else {
            throw KomgaConnectionError.invalidResponse
        }
        let libraries: [KomgaLibrary] = try await json(
            "api/v1/libraries", at: baseURL, using: authentication, session: session, target: .libraries
        )
        try Task.checkCancellation()
        return KomgaConnection(profile: ServerProfile(baseURL: baseURL, account: account), libraries: libraries)
    }

    func catalogPage(
        _ page: Int,
        pageSize: Int = 24,
        at address: URL,
        credentials: ServerCredentials,
        libraryNames: [String: String] = [:]
    ) async throws -> PocketCatalogPage {
        guard (0...Int(Int32.max)).contains(page), (1...100).contains(pageSize) else {
            throw KomgaConnectionError.invalidCatalogPage
        }
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let body = try JSONEncoder().encode(KomgaAvailableSeriesQuery())
        let result: KomgaCatalogPage<KomgaSeriesRecord> = try await json(
            "api/v1/series/list", at: baseURL, using: authentication, session: Self.apiSession,
            query: [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "size", value: String(pageSize)),
                URLQueryItem(name: "sort", value: "metadata.titleSort,asc"),
                URLQueryItem(name: "sort", value: "name,asc")
            ],
            body: body, target: .catalog
        )
        let nextPage = try result.nextPage(after: page)
        let items = result.content.map { series in
            series.manga(libraryName: libraryNames[series.libraryId] ?? "", cover: .coverReference(series.id))
        }
        return PocketCatalogPage(items: items, nextPage: nextPage, totalCount: result.totalElements)
    }

    func catalogChanges(
        _ page: Int,
        pageSize: Int = 100,
        at address: URL,
        credentials: ServerCredentials,
        libraryNames: [String: String]
    ) async throws -> PocketCatalogChangesPage {
        guard (0...Int(Int32.max)).contains(page), (1...100).contains(pageSize) else {
            throw KomgaConnectionError.invalidCatalogPage
        }
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let result: KomgaCatalogPage<KomgaSeriesRecord> = try await json(
            "api/v1/series/latest", at: baseURL, using: authentication, session: Self.apiSession,
            query: [URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "size", value: String(pageSize))],
            target: .catalog
        )
        let changes = try result.content.map { series in
            guard let modified = series.catalogLastModified, let isDeleted = series.deleted else {
                throw KomgaConnectionError.invalidResponse
            }
            let manga = series.manga(libraryName: libraryNames[series.libraryId] ?? "", cover: .coverReference(series.id))
            return PocketCatalogChange(item: manga, lastModified: modified, isDeleted: isDeleted)
        }
        return PocketCatalogChangesPage(changes: changes, nextPage: try result.nextPage(after: page))
    }

    func recentSeries(
        _ feed: PocketRecentSeriesFeed,
        at address: URL,
        credentials: ServerCredentials,
        libraryNames: [String: String] = [:]
    ) async throws -> [PocketManga] {
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let result: KomgaCatalogPage<KomgaSeriesRecord> = try await json(
            "api/v1/series/\(feed.rawValue)", at: baseURL, using: authentication, session: Self.apiSession,
            query: [URLQueryItem(name: "size", value: "12"), URLQueryItem(name: "deleted", value: "false")],
            target: .catalog
        )
        _ = try result.nextPage(after: 0)
        return result.content.prefix(12).filter { $0.deleted != true }.map { series in
            series.manga(libraryName: libraryNames[series.libraryId] ?? "", cover: .coverReference(series.id))
        }
    }

    func collections(at address: URL, credentials: ServerCredentials) async throws -> [PocketServerCollection] {
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let result: KomgaCatalogPage<PocketServerCollection> = try await json(
            "api/v1/collections", at: baseURL, using: authentication, session: Self.apiSession,
            query: [URLQueryItem(name: "size", value: "12")], target: .catalog
        )
        _ = try result.nextPage(after: 0)
        return result.content.prefix(12).filter { Self.validIdentifier($0.id) && !$0.name.isEmpty }
    }

    func collectionSeries(
        _ id: String,
        at address: URL,
        credentials: ServerCredentials,
        libraryNames: [String: String] = [:]
    ) async throws -> [PocketManga] {
        guard Self.validIdentifier(id) else { throw KomgaConnectionError.contentUnavailable }
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        var manga: [PocketManga] = []
        var seen: Set<String> = []
        var next: Int? = 0
        while let page = next {
            let result: KomgaCatalogPage<KomgaSeriesRecord> = try await json(
                "api/v1/collections/\(id)/series", at: baseURL, using: authentication, session: Self.apiSession,
                query: [
                    URLQueryItem(name: "page", value: String(page)),
                    URLQueryItem(name: "size", value: "50"),
                    URLQueryItem(name: "deleted", value: "false")
                ],
                target: .catalog
            )
            manga.append(contentsOf: result.content.lazy.filter { $0.deleted != true && seen.insert($0.id).inserted }.map { series in
                series.manga(libraryName: libraryNames[series.libraryId] ?? "", cover: .coverReference(series.id))
            })
            next = try result.nextPage(after: page)
        }
        return manga
    }

    func cover(seriesID: String, at address: URL, credentials: ServerCredentials) async throws -> Data {
        guard Self.validIdentifier(seriesID) else { throw KomgaConnectionError.contentUnavailable }
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        return try await image(
            "api/v1/series/\(seriesID)/thumbnail", at: baseURL, using: authentication, session: Self.apiSession,
            target: .cover
        )
    }

    func continueReading(
        at address: URL,
        credentials: ServerCredentials,
        libraryNames: [String: String] = [:]
    ) async throws -> [PocketManga] {
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let body = try JSONEncoder().encode(KomgaBooksInProgressQuery())
        let result: KomgaCatalogPage<KomgaBookRecord> = try await json(
            "api/v1/books/list", at: baseURL, using: authentication, session: Self.apiSession,
            query: [
                URLQueryItem(name: "size", value: "32"),
                URLQueryItem(name: "sort", value: "readProgress.readDate,desc")
            ],
            body: body, target: .recents
        )
        _ = try result.nextPage(after: 0)
        var seen: Set<String> = []
        var items: [PocketManga] = []
        for book in result.content {
            let chapter = book.chapter
            guard !book.deleted, chapter.isReadable, !book.seriesId.isEmpty,
                  let progress = book.readProgress, !progress.completed,
                  chapter.usesEPUBReader || (progress.page > 0 && progress.page <= chapter.pageCount),
                  seen.insert(book.seriesId).inserted else { continue }
            items.append(book.continuingManga(libraryName: libraryNames[book.libraryId] ?? ""))
        }
        return items
    }

    func readProgress(bookID: String, at address: URL, credentials: ServerCredentials) async throws -> PocketServerProgress? {
        guard Self.validIdentifier(bookID) else { throw KomgaConnectionError.contentUnavailable }
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let book: KomgaBookProgressRecord = try await json(
            "api/v1/books/\(bookID)", at: baseURL, using: authentication, session: Self.apiSession, target: .progress
        )
        guard book.id == bookID else { throw KomgaConnectionError.invalidResponse }
        return book.readProgress?.serverProgress
    }

    func writeProgress(
        bookID: String,
        page: Int,
        completed: Bool,
        at address: URL,
        credentials: ServerCredentials
    ) async throws {
        guard Self.validIdentifier(bookID) else { throw KomgaConnectionError.contentUnavailable }
        guard completed || (1...Int(Int32.max)).contains(page) else {
            throw KomgaConnectionError.progressRejected
        }
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let body = try JSONEncoder().encode(KomgaBookProgressUpdate(page: page, completed: completed))
        _ = try await response(
            "api/v1/books/\(bookID)/read-progress", at: baseURL, using: authentication,
            session: Self.apiSession, accept: "application/json", query: [], body: body, method: .patch, target: .progress
        )
    }

    func epubAccess(
        for bookID: String,
        scope: PocketProgressScope,
        credentials: ServerCredentials,
        checkActive: @escaping @Sendable () async throws -> Void
    ) throws -> KomgaEPUBAccess {
        guard Self.validIdentifier(bookID) else { throw KomgaConnectionError.contentUnavailable }
        let base = try Self.serverURL(from: scope.server.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let bookURL = base.appending(path: "api/v1/books/\(bookID)", directoryHint: .isDirectory)
        return KomgaEPUBAccess(scope: scope, bookURL: bookURL) { url, endpoint, range, body in
            try await checkActive()
            let (target, accept): (RequestTarget, String) = switch endpoint {
            case .manifest: (.epubManifest, "application/webpub+json, application/json")
            case .resource: (.epubResource, "*/*")
            case .positions: (.epubPositions, "application/vnd.readium.position-list+json, application/json")
            case .progression: (.epubProgression, "application/vnd.readium.progression+json, application/json")
            }
            let result = try await response(
                at: url, using: authentication, session: Self.apiSession, accept: accept,
                body: body, method: body == nil ? .get : .put, target: target, timeout: 15, range: range
            )
            try await checkActive()
            return result
        }
    }

    func chapters(of seriesID: String, at address: URL, credentials: ServerCredentials) async throws -> [PocketChapter] {
        try Task.checkCancellation()
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let body = try JSONEncoder().encode(KomgaSeriesBooksQuery(seriesID: seriesID))
        let session = Self.apiSession

        var chapters: [PocketChapter] = []
        var pageNumber = 0
        while true {
            let page: KomgaCatalogPage<KomgaBookRecord> = try await json(
                "api/v1/books/list", at: baseURL, using: authentication, session: session,
                query: [
                    URLQueryItem(name: "page", value: String(pageNumber)),
                    URLQueryItem(name: "size", value: "100"),
                    URLQueryItem(name: "sort", value: "metadata.numberSort,asc")
                ],
                body: body, target: .chapters
            )
            let nextPage = try page.nextPage(after: pageNumber)
            chapters.append(contentsOf: page.content.lazy.filter { !$0.deleted }.map(\.chapter))
            guard let nextPage else { return chapters }
            pageNumber = nextPage
        }
    }

    func downloadChapter(bookID: String, at address: URL, credentials: ServerCredentials) async throws -> PocketChapter {
        guard Self.validIdentifier(bookID) else { throw KomgaConnectionError.contentUnavailable }
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let book: KomgaBookRecord = try await json(
            "api/v1/books/\(bookID)", at: baseURL, using: authentication, session: Self.apiSession, target: .downloadChapter
        )
        guard book.id == bookID else { throw KomgaConnectionError.invalidResponse }
        guard !book.deleted else { throw KomgaConnectionError.contentUnavailable }
        return book.chapter
    }

    func page(
        _ number: Int, bookID: String, at address: URL, credentials: ServerCredentials,
        reloadForDownload: Bool = false
    ) async throws -> PocketArtwork {
        try Task.checkCancellation()
        guard number > 0, Self.validIdentifier(bookID) else {
            throw KomgaConnectionError.pageUnavailable
        }
        let baseURL = try Self.serverURL(from: address.absoluteString)
        let authentication = try Self.authentication(for: credentials)
        let bytes = try await image(
            "api/v1/books/\(bookID)/pages/\(number)", at: baseURL, using: authentication, session: Self.apiSession,
            query: [URLQueryItem(name: "convert", value: "jpeg")], target: reloadForDownload ? .downloadPage : .page
        )
        return .bytes(bytes)
    }

    private enum RequestTarget: String, Sendable {
        case identity
        case libraries
        case catalog
        case recents
        case chapters
        case downloadChapter
        case cover
        case page
        case downloadPage
        case progress
        case epubManifest
        case epubResource
        case epubPositions
        case epubProgression

        var isPage: Bool { self == .page || self == .downloadPage }

        var isEPUB: Bool {
            switch self {
            case .epubManifest, .epubResource, .epubPositions, .epubProgression: true
            default: false
            }
        }
    }

    private enum RequestMethod: String {
        case get = "GET"
        case post = "POST"
        case patch = "PATCH"
        case put = "PUT"
    }

    private static func ephemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: KomgaRedirectDelegate(), delegateQueue: nil)
    }

    private func json<Value: Decodable & Sendable>(
        _ path: String,
        at baseURL: URL,
        using authentication: (field: String, value: String),
        session: URLSession,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        target: RequestTarget
    ) async throws -> Value {
        let (data, _) = try await response(
            path, at: baseURL, using: authentication, session: session, accept: "application/json",
            query: query, body: body, method: body == nil ? .get : .post, target: target
        )
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw KomgaConnectionError.invalidResponse
        }
    }

    private func image(
        _ path: String,
        at baseURL: URL,
        using authentication: (field: String, value: String),
        session: URLSession,
        query: [URLQueryItem] = [],
        target: RequestTarget,
        timeout: TimeInterval = 15
    ) async throws -> Data {
        let (data, http) = try await response(
            path, at: baseURL, using: authentication, session: session, accept: "image/*",
            query: query, target: target, timeout: timeout
        )
        guard !data.isEmpty, http.mimeType?.hasPrefix("image/") == true else {
            throw KomgaConnectionError.invalidResponse
        }
        return data
    }

    private func response(
        _ path: String,
        at baseURL: URL,
        using authentication: (field: String, value: String),
        session: URLSession,
        accept: String,
        query: [URLQueryItem],
        body: Data? = nil,
        method: RequestMethod = .get,
        target: RequestTarget,
        timeout: TimeInterval = 15
    ) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let endpoint = baseURL.appending(path: path, directoryHint: .notDirectory)
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw KomgaConnectionError.invalidAddress
        }
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw KomgaConnectionError.invalidAddress }

        return try await response(at: url, using: authentication, session: session, accept: accept,
                                  body: body, method: method, target: target, timeout: timeout)
    }

    private func response(
        at url: URL,
        using authentication: (field: String, value: String),
        session: URLSession,
        accept: String,
        body: Data?,
        method: RequestMethod,
        target: RequestTarget,
        timeout: TimeInterval,
        range: String? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method.rawValue
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(authentication.value, forHTTPHeaderField: authentication.field)
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        if target == .downloadChapter || target == .downloadPage {
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        #if DEBUG
        let started = DispatchTime.now().uptimeNanoseconds
        let traceLabel = "\(target.rawValue) \(method.rawValue)"
        #endif

        let data: Data
        let response: URLResponse
        do {
            if target.isEPUB {
                (data, response) = try await Self.epubResponse(for: request, using: session)
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch let error as URLError {
            #if DEBUG
            KomgaNetworkTrace.write(traceLabel, elapsedSince: started, result: "url-error=\(error.code.rawValue)")
            #endif
            try Task.checkCancellation()
            switch error.code {
            case .cancelled:
                throw CancellationError()
            case .userAuthenticationRequired, .userCancelledAuthentication:
                throw KomgaConnectionError.invalidCredentials
            case .timedOut:
                throw KomgaConnectionError.timeout
            case .notConnectedToInternet, .networkConnectionLost:
                throw KomgaConnectionError.networkUnavailable
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
                throw KomgaConnectionError.secureConnectionFailed
            case .httpTooManyRedirects:
                throw KomgaConnectionError.redirected
            default:
                throw KomgaConnectionError.unreachable
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as KomgaEPUBError {
            throw error
        } catch {
            #if DEBUG
            KomgaNetworkTrace.write(traceLabel, elapsedSince: started, result: "transport-error")
            #endif
            try Task.checkCancellation()
            throw KomgaConnectionError.unreachable
        }

        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw KomgaConnectionError.invalidResponse }
        #if DEBUG
        KomgaNetworkTrace.write(traceLabel, elapsedSince: started, result: "http=\(http.statusCode) bytes=\(data.count)")
        #endif

        switch http.statusCode {
        case 200 where method != .patch && method != .put,
             204 where method == .patch || method == .put || target == .epubProgression,
             206 where target == .epubResource:
            return (data, http)
        case 300..<400:
            throw KomgaConnectionError.redirected
        case 401:
            throw KomgaConnectionError.invalidCredentials
        case 403:
            switch target {
            case .identity: throw KomgaConnectionError.signInForbidden
            case .libraries: throw KomgaConnectionError.librariesForbidden
            case .catalog, .recents, .chapters, .downloadChapter, .cover, .progress,
                 .epubManifest, .epubResource, .epubPositions, .epubProgression:
                throw KomgaConnectionError.contentForbidden
            case .page, .downloadPage: throw KomgaConnectionError.pageForbidden
            }
        case 400 where target.isPage, 404 where target.isPage:
            throw KomgaConnectionError.pageUnavailable
        case 400 where target == .progress && method == .patch:
            throw KomgaConnectionError.progressRejected
        case 400 where target == .epubProgression && method == .put:
            throw KomgaConnectionError.progressRejected
        case 400 where target == .epubResource, 404 where target == .epubResource:
            throw KomgaEPUBError.resourceUnavailable
        case 409 where target == .epubProgression && method == .put:
            throw KomgaEPUBError.progressConflict
        case 404 where target == .progress || target == .downloadChapter:
            throw KomgaConnectionError.contentUnavailable
        case 404, 405, 410:
            throw KomgaConnectionError.endpointUnavailable
        case 408, 504:
            throw KomgaConnectionError.timeout
        default:
            throw KomgaConnectionError.unexpectedStatus(http.statusCode)
        }
    }

    private static func epubResponse(for request: URLRequest, using session: URLSession) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 206 else {
            return (Data(), response)
        }

        let limit = 64 * 1024 * 1024
        guard response.expectedContentLength <= Int64(limit) else {
            throw KomgaEPUBError.resourceUnavailable
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in bytes {
            guard data.count < limit else {
                throw KomgaEPUBError.resourceUnavailable
            }
            data.append(byte)
        }
        return (data, response)
    }

    private static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
        }
    }

    private static func serverURL(from address: String) throws -> URL {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty,
              input.rangeOfCharacter(from: .controlCharacters) == nil,
              !input.contains("\\"),
              !input.hasPrefix("/") else {
            throw KomgaConnectionError.invalidAddress
        }

        let absoluteAddress = input.contains("://") ? input : "https://\(input)"
        guard var components = URLComponents(string: absoluteAddress),
              let host = components.host, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw KomgaConnectionError.invalidAddress
        }
        guard components.scheme?.lowercased() == "https" else { throw KomgaConnectionError.httpsRequired }
        if let port = components.port, !(1...65535).contains(port) {
            throw KomgaConnectionError.invalidAddress
        }

        var path = components.percentEncodedPath
        for segment in path.split(separator: "/") {
            guard let decoded = String(segment).removingPercentEncoding,
                  decoded != ".", decoded != "..",
                  !decoded.contains("/"), !decoded.contains("\\"),
                  decoded.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw KomgaConnectionError.invalidAddress
            }
        }
        // Preserve reverse-proxy base paths, including their original percent encoding.
        while path.last == "/" {
            path.removeLast()
        }
        components.percentEncodedPath = path
        components.scheme = "https"
        guard let url = components.url else { throw KomgaConnectionError.invalidAddress }
        return url
    }

    private static func authentication(for credentials: ServerCredentials) throws -> (field: String, value: String) {
        switch credentials.kind {
        case .password:
            let username = credentials.username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !username.isEmpty, !credentials.secret.isEmpty,
                  !username.contains(":"),
                  username.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw KomgaConnectionError.invalidPasswordInput
            }
            let encoded = Data("\(username):\(credentials.secret)".utf8).base64EncodedString()
            return ("Authorization", "Basic \(encoded)")
        case .apiKey:
            let key = credentials.secret.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw KomgaConnectionError.invalidAPIKeyInput
            }
            return ("X-API-Key", key)
        }
    }
}

#if DEBUG
private enum KomgaNetworkTrace {
    private static let enabled = ProcessInfo.processInfo.arguments.contains("--pocket-network-trace")

    static func write(_ label: String, elapsedSince start: UInt64, result: String) {
        guard enabled else { return }
        let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let line = "[KomgaTrace] \(label) elapsed_ms=\(elapsed) \(result)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
#endif

private final class KomgaRedirectDelegate: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard var originalRequest = task.originalRequest,
              let originalURL = originalRequest.url,
              let redirectedURL = request.url,
              let original = URLComponents(url: originalURL, resolvingAgainstBaseURL: true),
              let redirected = URLComponents(url: redirectedURL, resolvingAgainstBaseURL: true),
              redirected.scheme?.lowercased() == "https",
              redirected.host?.lowercased() == original.host?.lowercased(),
              (redirected.port ?? 443) == (original.port ?? 443),
              redirected.user == nil, redirected.password == nil,
              redirected.percentEncodedQuery == original.percentEncodedQuery, redirected.fragment == nil,
              redirected.percentEncodedPath == original.percentEncodedPath + "/" else {
            completionHandler(nil)
            return
        }

        // A same-origin redirect may add a trailing slash to the exact API path.
        originalRequest.url = redirectedURL
        completionHandler(originalRequest)
    }
}

enum KomgaConnectionError: LocalizedError {
    case invalidAddress
    case httpsRequired
    case invalidPasswordInput
    case invalidAPIKeyInput
    case invalidCredentials
    case signInForbidden
    case librariesForbidden
    case contentForbidden
    case pageForbidden
    case pageUnavailable
    case contentUnavailable
    case invalidCatalogPage
    case progressRejected
    case redirected
    case endpointUnavailable
    case invalidResponse
    case networkUnavailable
    case timeout
    case secureConnectionFailed
    case unreachable
    case unexpectedStatus(Int)

    var isOfflineTransport: Bool {
        switch self {
        case .networkUnavailable, .unreachable, .timeout: true
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "请输入 Komga 服务器的地址。地址可以包含端口或安装路径，请在下方填写账号信息。"
        case .httpsRequired:
            return "请使用 HTTPS 地址连接 Komga。"
        case .invalidPasswordInput:
            return "请输入有效的 Komga 账号和密码。"
        case .invalidAPIKeyInput:
            return "请输入 Komga 生成的 API Key。"
        case .invalidCredentials:
            return "Komga 未接受登录凭据。请检查账号、密码或 API Key。"
        case .signInForbidden:
            return "服务器拒绝了这次登录。请检查账号权限和服务器的访问设置。"
        case .librariesForbidden:
            return "已验证账号。请检查这个账号在 Komga 中的漫画库访问权限。"
        case .contentForbidden:
            return "Komga 拒绝读取这项内容。请检查账号的漫画库访问权限。"
        case .pageForbidden:
            return "Komga 拒绝读取页图。请检查这个账号的在线阅读权限。"
        case .pageUnavailable:
            return "这页在 Komga 上不可用，可能已被移除。"
        case .contentUnavailable:
            return "这项内容在 Komga 上不可用，可能已被移除。"
        case .invalidCatalogPage:
            return "漫画库加载中断，请刷新后重试。"
        case .progressRejected:
            return "Komga 未接受这次进度更新。请重新打开漫画后再试。"
        case .redirected:
            return "服务器把请求重定向到了其他地址。请输入可直接访问 Komga 的 HTTPS 地址。"
        case .endpointUnavailable:
            return "这个地址没有可用的 Komga API。请检查服务器地址、安装路径和 Komga 版本。"
        case .invalidResponse:
            return "服务器的响应与 Komga API 格式不符。请检查地址是否直接指向 Komga。"
        case .networkUnavailable:
            return "网络不可用或连接已中断。请检查网络后重试。"
        case .timeout:
            return "连接 Komga 超时。请确认服务器在线后重试。"
        case .secureConnectionFailed:
            return "无法建立安全连接。请检查服务器的 HTTPS 证书。"
        case .unreachable:
            return "无法连接到服务器。请检查服务器地址和网络。"
        case .unexpectedStatus(let status):
            return "服务器返回 HTTP \(status)。请稍后重试，或检查服务器状态。"
        }
    }
}
