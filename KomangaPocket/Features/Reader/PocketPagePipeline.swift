import Foundation

@MainActor
final class PocketPagePipeline {
    private let scope: PocketProgressScope
    private let pageCount: Int
    private let fetch: @MainActor (Int) async throws -> Data
    private let images = PocketImageRequests(maximumActiveRequests: 3, countLimit: 8, totalCostLimit: 32 * 1024 * 1024)
    private var anchor: Int?
    private var prefetch: Task<Void, Never>?
    private var stopped = false

    init(scope: PocketProgressScope, pageCount: Int, fetch: @escaping @MainActor (Int) async throws -> Data) {
        self.scope = scope
        self.pageCount = pageCount
        self.fetch = fetch
    }

    func page(_ number: Int) async throws -> PocketArtwork {
        .bytes(try await data(for: number))
    }

    func didPresent(_ number: Int) {
        guard !stopped, number != anchor, number > 0, number <= pageCount else { return }
        let previous = anchor
        anchor = number

        // A visible neighbor can share an in-flight prefetch. Only the subscriber is canceled.
        prefetch?.cancel()
        let direction = previous.map { $0 > number ? -1 : 1 } ?? 1
        let neighbors = [number + direction, number + direction * 2, number - direction]
            .filter { $0 > 0 && $0 <= pageCount }
        prefetch = Task(priority: .utility) { [weak self] in
            for neighbor in neighbors {
                guard !Task.isCancelled, let self else { return }
                _ = try? await self.data(for: neighbor)
            }
        }
    }

    func stop() {
        stopped = true
        prefetch?.cancel()
        prefetch = nil
        images.reset()
    }

    private func data(for page: Int) async throws -> Data {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        guard page > 0, page <= pageCount else { throw KomgaConnectionError.pageUnavailable }
        return try await images.data(for: String(page), scope: scope) { [fetch] in
            try await fetch(page)
        }
    }
}
