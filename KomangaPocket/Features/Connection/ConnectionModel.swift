import Foundation
import Observation

@MainActor
@Observable
final class ConnectionModel {
    private let client = KomgaClient()
    private let store = ConnectionStore()
    private let coverCache = NSCache<NSString, NSData>()
    @ObservationIgnored private var credentials: ServerCredentials?

    private(set) var didRestore = false
    private(set) var profile: ServerProfile?
    private(set) var libraries: [KomgaLibrary]?
    private(set) var isWorking = false
    private(set) var initialAddress = ""
    private(set) var signInError: String?
    private(set) var connectionError: String?

    init() {
        coverCache.countLimit = 160
        coverCache.totalCostLimit = 28 * 1024 * 1024
    }

    var progressScope: PocketProgressScope? {
        profile.map { PocketProgressScope(server: $0.baseURL, accountID: $0.account.id) }
    }

    func restore() async {
        guard !didRestore else { return }

        initialAddress = store.lastAddress ?? ""
        do {
            if let (savedProfile, savedCredentials) = try store.load() {
                profile = savedProfile
                credentials = savedCredentials
            }
        } catch {
            signInError = error.localizedDescription
        }
        didRestore = true
        await refresh()
    }

    func connect(address: String, credentials: ServerCredentials) async {
        guard !isWorking, profile == nil else { return }

        isWorking = true
        signInError = nil
        defer { isWorking = false }

        do {
            let result = try await client.connect(address: address, credentials: credentials)
            try Task.checkCancellation()
            try store.save(profile: result.profile, credentials: credentials)
            self.credentials = credentials
            apply(result)
        } catch {
            if !Task.isCancelled {
                signInError = error.localizedDescription
            }
        }
    }

    func refresh() async {
        guard !isWorking, let profile, let credentials else { return }

        isWorking = true
        connectionError = nil
        defer { isWorking = false }

        do {
            let result = try await client.connect(
                address: profile.baseURL.absoluteString,
                credentials: credentials
            )
            try Task.checkCancellation()
            guard result.profile.account.id == profile.account.id else {
                libraries = nil
                connectionError = "服务器返回了不同的账号，请移除连接后重新登录。"
                return
            }
            apply(result)
        } catch {
            if !Task.isCancelled {
                libraries = nil
                connectionError = error.localizedDescription
            }
        }
    }

    func disconnect() throws {
        guard !isWorking else { return }
        try store.clear()
        profile = nil
        credentials = nil
        libraries = nil
        coverCache.removeAllObjects()
        connectionError = nil
        signInError = nil
    }

    func catalogPage(_ page: Int) async throws -> PocketCatalogPage {
        let (scope, credentials, libraries) = try authorizedCatalog()
        return try await client.catalogPage(
            page, at: scope.server, credentials: credentials, libraryNames: names(of: libraries)
        )
    }

    func continueReading() async throws -> [PocketManga] {
        let (scope, credentials, libraries) = try authorizedCatalog()
        return try await client.continueReading(
            at: scope.server, credentials: credentials, libraryNames: names(of: libraries)
        )
    }

    func cover(seriesID: String) async throws -> Data {
        let (scope, credentials, _) = try authorizedCatalog()
        let cacheKey = seriesID as NSString
        if let cached = coverCache.object(forKey: cacheKey) { return cached as Data }
        let data = try await client.cover(seriesID: seriesID, at: scope.server, credentials: credentials)
        try Task.checkCancellation()
        guard scope == progressScope else { throw CatalogAccessError.notConnected }
        coverCache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
        return data
    }

    func chapters(of mangaID: String) async throws -> [PocketChapter] {
        guard let profile, let credentials else { throw CatalogAccessError.notConnected }
        return try await client.chapters(of: mangaID, at: profile.baseURL, credentials: credentials)
    }

    func page(_ number: Int, bookID: String) async throws -> PocketArtwork {
        guard let profile, let credentials else { throw CatalogAccessError.notConnected }
        return try await client.page(number, bookID: bookID, at: profile.baseURL, credentials: credentials)
    }

    func readProgress(bookID: String, scope: PocketProgressScope) async throws -> PocketServerProgress? {
        let (activeScope, credentials, _) = try authorizedCatalog()
        guard scope == activeScope else { throw CatalogAccessError.notConnected }
        return try await client.readProgress(bookID: bookID, at: scope.server, credentials: credentials)
    }

    func writeProgress(bookID: String, page: Int, completed: Bool, scope: PocketProgressScope) async throws {
        let (activeScope, credentials, _) = try authorizedCatalog()
        guard scope == activeScope else { throw CatalogAccessError.notConnected }
        try await client.writeProgress(bookID: bookID, page: page, completed: completed, at: scope.server, credentials: credentials)
    }

    private func authorizedCatalog() throws -> (PocketProgressScope, ServerCredentials, [KomgaLibrary]) {
        guard let scope = progressScope, let credentials, let libraries else { throw CatalogAccessError.notConnected }
        return (scope, credentials, libraries)
    }

    private func names(of libraries: [KomgaLibrary]) -> [String: String] {
        Dictionary(libraries.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private func apply(_ result: KomgaConnection) {
        profile = result.profile
        libraries = result.libraries
        initialAddress = result.profile.baseURL.absoluteString
        connectionError = nil
    }
}

private enum CatalogAccessError: LocalizedError {
    case notConnected

    var errorDescription: String? { "请先连接 Komga 服务器。" }
}
