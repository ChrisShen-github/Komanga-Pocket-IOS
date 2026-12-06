import Foundation
import Network
import Observation

@MainActor
@Observable
final class ConnectionModel {
    private let client = KomgaClient()
    private let store = ConnectionStore()
    private let covers = PocketImageRequests(maximumActiveRequests: 4, countLimit: 160, totalCostLimit: 28 * 1024 * 1024)
    let media = PocketMediaStore.shared
    let downloads = PocketDownloadModel(execution: PocketDownloadExecution.shared)
    @ObservationIgnored private var credentials: ServerCredentials?
    @ObservationIgnored private var coverCacheGeneration = 0

    private(set) var didRestore = false
    private(set) var savedServers: [SavedKomgaServer] = []
    private(set) var activeServerID: UUID?
    private(set) var profile: ServerProfile?
    private(set) var libraries: [KomgaLibrary]?
    private(set) var isWorking = false
    private(set) var initialAddress = ""
    private(set) var signInError: String?
    private(set) var connectionError: String?
    private(set) var networkAvailable = true

    var progressScope: PocketProgressScope? {
        profile.map { PocketProgressScope(server: $0.baseURL, accountID: $0.account.id) }
    }

    var canSyncProgress: Bool { networkAvailable && libraries != nil }

    func restore() async {
        guard !didRestore else { return }

        initialAddress = store.lastAddress ?? ""
        do {
            savedServers = try store.savedServers()
            if let (server, savedCredentials) = try store.load() {
                activate(server, credentials: savedCredentials)
            }
        } catch {
            signInError = error.localizedDescription
        }
        didRestore = true
        await refresh()
    }

    @discardableResult
    func connect(address: String, credentials: ServerCredentials) async -> Bool {
        guard !isWorking else { return false }

        isWorking = true
        signInError = nil
        defer { isWorking = false }

        do {
            let result = try await client.connect(address: address, credentials: credentials)
            try Task.checkCancellation()
            let server = try store.save(profile: result.profile, credentials: credentials)
            savedServers = try store.savedServers()
            activate(server, credentials: credentials)
            apply(result)
            return true
        } catch {
            if !Task.isCancelled {
                signInError = error.localizedDescription
            }
            return false
        }
    }

    func selectServer(_ id: UUID) async throws {
        guard !isWorking, id != activeServerID else { return }
        let (server, credentials) = try store.select(id)
        activate(server, credentials: credentials)
        await refresh()
    }

    func renameServer(_ id: UUID, to name: String) throws {
        try store.rename(id, to: name)
        savedServers = try store.savedServers()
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
                covers.reset()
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

    func watchNetworkAvailability() async {
        let monitor = NWPathMonitor()
        let availability = AsyncStream<Bool>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "KomangaPocket.connectivity"))
        }
        var previous: Bool?
        for await isAvailable in availability {
            let reconnected = previous == false && isAvailable
            previous = isAvailable
            networkAvailable = isAvailable
            if reconnected && connectionError != nil { await refresh() }
        }
    }

    func removeServer(_ server: SavedKomgaServer) async throws {
        guard !isWorking else { return }
        if activeServerID == server.id { await downloads.activate(nil) }
        try store.remove(server.id)
        savedServers = try store.savedServers()
        if activeServerID == server.id {
            deactivate()
            if let (next, credentials) = try store.load() {
                activate(next, credentials: credentials)
                await refresh()
            }
        }
        PocketReadingStore().clear(scope: server.scope)
        PocketBookmarks.removeAccount(server.scope)
        PocketFavoritesModel.removeAccount(server.scope)
        try await media.removeAccount(in: server.scope)
    }

    func clearCache(in scope: PocketProgressScope) async throws {
        if scope == progressScope {
            coverCacheGeneration += 1
            covers.reset()
        }
        try await media.clearCache(in: scope)
    }

    func catalogPage(_ page: Int, pageSize: Int = 100) async throws -> PocketCatalogPage {
        let (scope, credentials, libraries) = try authorizedCatalog()
        return try await client.catalogPage(
            page, pageSize: pageSize, at: scope.server, credentials: credentials, libraryNames: names(of: libraries)
        )
    }

    func catalogChanges(_ page: Int, pageSize: Int = 100, in scope: PocketProgressScope) async throws -> PocketCatalogChangesPage {
        let (activeScope, credentials, libraries) = try authorizedCatalog()
        guard scope == activeScope else { throw CancellationError() }
        return try await client.catalogChanges(
            page, pageSize: pageSize, at: scope.server, credentials: credentials, libraryNames: names(of: libraries)
        )
    }

    func continueReading() async throws -> [PocketManga] {
        let (scope, credentials, libraries) = try authorizedCatalog()
        return try await client.continueReading(
            at: scope.server, credentials: credentials, libraryNames: names(of: libraries)
        )
    }

    func recentSeries(_ feed: PocketRecentSeriesFeed) async throws -> [PocketManga] {
        let (scope, credentials, libraries) = try authorizedCatalog()
        return try await client.recentSeries(feed, at: scope.server, credentials: credentials, libraryNames: names(of: libraries))
    }

    func collections() async throws -> [PocketServerCollection] {
        let (scope, credentials, _) = try authorizedCatalog()
        return try await client.collections(at: scope.server, credentials: credentials)
    }

    func collectionSeries(_ id: String) async throws -> [PocketManga] {
        let (scope, credentials, libraries) = try authorizedCatalog()
        return try await client.collectionSeries(id, at: scope.server, credentials: credentials, libraryNames: names(of: libraries))
    }

    func warmMissingCovers(in seriesIDs: [String], scope: PocketProgressScope) async throws {
        let generation = coverCacheGeneration
        for id in seriesIDs {
            try Task.checkCancellation()
            let status = await media.coverWarmupStatus(for: id, in: scope)
            guard scope == progressScope, generation == coverCacheGeneration,
                  networkAvailable, libraries != nil else { throw CancellationError() }
            switch status {
            case .cached:
                continue
            case .full:
                return
            case .missing:
                break
            }
            do {
                _ = try await cover(seriesID: id, allowsEviction: false)
                try Task.checkCancellation()
                let event = PocketCoverWarmupEvent(scope: scope, seriesID: id)
                NotificationCenter.default.post(name: PocketCoverWarmupEvent.name, object: event)
            } catch let error as KomgaConnectionError {
                switch error {
                case .endpointUnavailable, .invalidResponse:
                    continue
                default:
                    throw error
                }
            }
        }
    }

    func cover(seriesID: String, allowsEviction: Bool = true) async throws -> Data {
        guard let scope = progressScope, let credentials else { throw CatalogAccessError.notConnected }
        let data = try await covers.data(for: seriesID, scope: scope) { [weak self, client, media] in
            guard self?.progressScope == scope else { throw CancellationError() }
            if self?.libraries == nil {
                if let cached = await media.cover(for: seriesID, in: scope) { return cached }
                throw CatalogAccessError.notConnected
            }
            if let fresh = await media.cover(for: seriesID, in: scope, freshWithin: 7 * 86_400) { return fresh }
            do {
                let data = try await client.cover(seriesID: seriesID, at: scope.server, credentials: credentials)
                try Task.checkCancellation()
                guard self?.progressScope == scope else { throw CancellationError() }
                try? await media.cacheCover(data, for: seriesID, in: scope, allowsEviction: allowsEviction)
                return data
            } catch {
                try Task.checkCancellation()
                if let cached = await media.cover(for: seriesID, in: scope) { return cached }
                throw error
            }
        }
        guard scope == progressScope else { throw CatalogAccessError.notConnected }
        return data
    }

    func chapters(of mangaID: String) async throws -> [PocketChapter] {
        let (scope, credentials, _) = try authorizedCatalog()
        let result = try await client.chapters(of: mangaID, at: scope.server, credentials: credentials)
        try Task.checkCancellation()
        guard scope == progressScope else { throw CancellationError() }
        try? await media.saveChapters(result, for: mangaID, in: scope)
        try Task.checkCancellation()
        guard scope == progressScope else { throw CancellationError() }
        await downloads.noteChapters(result, in: scope)
        try Task.checkCancellation()
        guard scope == progressScope else { throw CancellationError() }
        return result
    }

    func readerPage(_ chapter: PocketChapter, number: Int) async throws -> Data {
        try Task.checkCancellation()
        guard let scope = progressScope, let credentials else { throw CatalogAccessError.notConnected }
        let wasOffline = !networkAvailable
        let allowsSnapshot = wasOffline &&
            (chapter.downloadRevision != nil || !downloads.hasUnverifiedServerRevision(chapter.id))
        let stored = try await offlinePage(chapter, number: number, in: scope, allowsLegacy: allowsSnapshot)
        if let data = stored.data { return data }
        if !stored.hasDownload {
            let cached = await media.cachedReaderPage(number, chapter: chapter, in: scope)
            try Task.checkCancellation()
            guard scope == progressScope else { throw CancellationError() }
            if let cached { return cached }
        }

        let bytes: Data
        do {
            bytes = try await requestPage(chapter, number: number, in: scope, credentials: credentials,
                                          reloadForDownload: stored.hasDownload)
        } catch let error as KomgaConnectionError where
            stored.hasDownload && !wasOffline && chapter.downloadRevision != nil && error.isOfflineTransport {
            let snapshot = try await offlinePage(chapter, number: number, in: scope, allowsLegacy: true)
            if let data = snapshot.data { return data }
            throw error
        }
        if !stored.hasDownload {
            try? await media.cacheReaderPage(bytes, number: number, chapter: chapter, in: scope)
            try Task.checkCancellation()
            guard scope == progressScope else { throw CancellationError() }
        }
        return bytes
    }

    private func offlinePage(
        _ chapter: PocketChapter, number: Int, in scope: PocketProgressScope, allowsLegacy: Bool
    ) async throws -> (data: Data?, hasDownload: Bool) {
        let stored = await media.readDownloadPage(
            number, bookID: chapter.id, in: scope, expectedRevision: chapter.downloadRevision,
            allowsLegacy: allowsLegacy, expectedPageCount: chapter.pageCount
        )
        try Task.checkCancellation()
        guard scope == progressScope else { throw CancellationError() }
        if let updated = stored.updated { downloads.applyReadHealth(updated, in: scope) }
        return (stored.data, stored.hasDownload)
    }

    func offlineDownloadChapter(_ chapter: PocketChapter) async throws -> PocketChapter {
        let (scope, credentials, _) = try authorizedCatalog()
        let latest = try await client.downloadChapter(bookID: chapter.id, at: scope.server, credentials: credentials)
        try Task.checkCancellation()
        guard scope == progressScope else { throw CancellationError() }
        return latest
    }

    func downloadPage(_ chapter: PocketChapter, number: Int) async throws -> Data {
        let (scope, credentials, _) = try authorizedCatalog()
        return try await requestPage(chapter, number: number, in: scope, credentials: credentials, reloadForDownload: true)
    }

    private func requestPage(
        _ chapter: PocketChapter, number: Int, in scope: PocketProgressScope, credentials: ServerCredentials,
        reloadForDownload: Bool
    ) async throws -> Data {
        let result = try await client.page(
            number, bookID: chapter.id, at: scope.server, credentials: credentials, reloadForDownload: reloadForDownload
        )
        try Task.checkCancellation()
        guard scope == progressScope else { throw CancellationError() }
        guard case .bytes(let bytes) = result else { throw KomgaConnectionError.pageUnavailable }
        return bytes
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

    func epubAccess(for bookID: String) throws -> KomgaEPUBAccess {
        let (scope, credentials, _) = try authorizedCatalog()
        let serverID = activeServerID
        return try client.epubAccess(for: bookID, scope: scope, credentials: credentials) { @MainActor [weak self] in
            try Task.checkCancellation()
            guard let self, self.activeServerID == serverID, self.progressScope == scope,
                  self.credentials == credentials else { throw CancellationError() }
        }
    }

    private func authorizedCatalog() throws -> (PocketProgressScope, ServerCredentials, [KomgaLibrary]) {
        guard let scope = progressScope, let credentials, let libraries else { throw CatalogAccessError.notConnected }
        return (scope, credentials, libraries)
    }

    private func names(of libraries: [KomgaLibrary]) -> [String: String] {
        Dictionary(libraries.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private func activate(_ server: SavedKomgaServer, credentials: ServerCredentials) {
        deactivate()
        activeServerID = server.id
        profile = server.profile
        self.credentials = credentials
        initialAddress = server.profile.baseURL.absoluteString
    }

    private func deactivate() {
        activeServerID = nil
        profile = nil
        credentials = nil
        libraries = nil
        covers.reset()
        connectionError = nil
        signInError = nil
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
