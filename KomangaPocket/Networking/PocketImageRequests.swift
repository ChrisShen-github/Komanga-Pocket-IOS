import Foundation

@MainActor
final class PocketImageRequests {
    private struct Request {
        let id = UUID()
        let load: @MainActor () async throws -> Data
        var isPrefetch: Bool
        var waiters: [UUID: CheckedContinuation<Data, Error>] = [:]
    }

    private let cache = NSCache<NSString, NSData>()
    private let maximumActiveRequests: Int
    private var scope: PocketProgressScope?
    private var requests: [String: Request] = [:]
    private var queue: [String] = []
    private var active: [UUID: Task<Void, Never>] = [:]

    init(maximumActiveRequests: Int, countLimit: Int, totalCostLimit: Int) {
        self.maximumActiveRequests = maximumActiveRequests
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    func isCached(_ key: String, scope: PocketProgressScope) -> Bool {
        self.scope == scope && cache.object(forKey: key as NSString) != nil
    }

    func data(
        for seriesID: String,
        scope: PocketProgressScope,
        isPrefetch: Bool = false,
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
                    requests[seriesID] = Request(load: load, isPrefetch: isPrefetch)
                    queue.append(seriesID)
                } else if !isPrefetch {
                    requests[seriesID]?.isPrefetch = false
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
            let index = queue.firstIndex { requests[$0]?.isPrefetch == false } ?? queue.startIndex
            let seriesID = queue.remove(at: index)
            guard let request = requests[seriesID] else { continue }
            let requestID = request.id
            let load = request.load
            active[requestID] = Task(priority: request.isPrefetch ? .utility : nil) { [weak self] in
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
