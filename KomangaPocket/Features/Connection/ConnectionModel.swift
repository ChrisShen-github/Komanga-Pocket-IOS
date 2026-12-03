import Foundation
import Observation

@MainActor
@Observable
final class ConnectionModel {
    private let client = KomgaClient()
    private let store = ConnectionStore()
    private let covers = PocketCoverRequests()
    @ObservationIgnored private var credentials: ServerCredentials?

    private(set) var didRestore = false
    private(set) var profile: ServerProfile?
    private(set) var libraries: [KomgaLibrary]?
    private(set) var isWorking = false
    private(set) var initialAddress = ""
    private(set) var signInError: String?
    private(set) var connectionError: String?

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

    func disconnect() throws {
        guard !isWorking else { return }
        try store.clear()
        profile = nil
        credentials = nil
        libraries = nil
        covers.reset()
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
        let data = try await covers.data(for: seriesID, scope: scope) { [client] in
            try await client.cover(seriesID: seriesID, at: scope.server, credentials: credentials)
        }
        guard scope == progressScope else { throw CatalogAccessError.notConnected }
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

@MainActor
private final class PocketCoverRequests {
    private struct Request {
        let id = UUID()
        let load: @MainActor () async throws -> Data
        var waiters: [UUID: CheckedContinuation<Data, Error>] = [:]
    }

    private let cache = NSCache<NSString, NSData>()
    private let maximumActiveRequests = 4
    private var scope: PocketProgressScope?
    private var requests: [String: Request] = [:]
    private var queue: [String] = []
    private var active: [UUID: Task<Void, Never>] = [:]

    init() {
        cache.countLimit = 160
        cache.totalCostLimit = 28 * 1024 * 1024
    }

    func data(
        for seriesID: String,
        scope: PocketProgressScope,
        load: @escaping @MainActor () async throws -> Data
    ) async throws -> Data {
        try Task.checkCancellation()
        if scope != self.scope {
            reset()
            self.scope = scope
        }
        if let cached = cache.object(forKey: seriesID as NSString) { return cached as Data }

        let waiterID = UUID()
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, self.scope == scope else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if requests[seriesID] == nil {
                    requests[seriesID] = Request(load: load)
                    queue.append(seriesID)
                }
                requests[seriesID]?.waiters[waiterID] = continuation
                startQueuedRequests()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(waiterID, for: seriesID) }
        }
        try Task.checkCancellation()
        guard self.scope == scope else { throw CancellationError() }
        return data
    }

    func reset() {
        scope = nil
        cache.removeAllObjects()
        queue.removeAll()
        let abandoned = requests
        requests.removeAll()
        for task in active.values { task.cancel() }
        for request in abandoned.values {
            for waiter in request.waiters.values { waiter.resume(throwing: CancellationError()) }
        }
    }

    private func cancel(_ waiterID: UUID, for seriesID: String) {
        guard let requestID = requests[seriesID]?.id,
              let waiter = requests[seriesID]?.waiters.removeValue(forKey: waiterID) else { return }
        waiter.resume(throwing: CancellationError())
        if requests[seriesID]?.waiters.isEmpty == true {
            requests.removeValue(forKey: seriesID)
            queue.removeAll { $0 == seriesID }
            active[requestID]?.cancel()
        }
    }

    private func startQueuedRequests() {
        while active.count < maximumActiveRequests, !queue.isEmpty {
            let seriesID = queue.removeFirst()
            guard let request = requests[seriesID] else { continue }
            let requestID = request.id
            let load = request.load
            active[requestID] = Task { [weak self] in
                let result: Result<Data, Error>
                do {
                    try Task.checkCancellation()
                    result = .success(try await load())
                } catch {
                    result = .failure(error)
                }
                self?.finish(requestID, for: seriesID, result: result)
            }
        }
    }

    private func finish(_ requestID: UUID, for seriesID: String, result: Result<Data, Error>) {
        // Count canceled transfers until they exit, so replacements cannot exceed the concurrency limit.
        active.removeValue(forKey: requestID)
        if let request = requests[seriesID], request.id == requestID {
            requests.removeValue(forKey: seriesID)
            if case .success(let data) = result {
                cache.setObject(data as NSData, forKey: seriesID as NSString, cost: data.count)
            }
            for waiter in request.waiters.values { waiter.resume(with: result) }
        }
        startQueuedRequests()
    }
}

private enum CatalogAccessError: LocalizedError {
    case notConnected

    var errorDescription: String? { "请先连接 Komga 服务器。" }
}
