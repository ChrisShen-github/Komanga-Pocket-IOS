import Foundation

enum PocketReadAhead: Int, CaseIterable, Sendable {
    case off = 0
    case light = 4
    case standard = 8
    case extended = 12

    static let storageKey = "pocket.reader.readAheadPages"
}

@MainActor
final class PocketPagePipeline {
    private struct Prefetch {
        let token: UUID
        let task: Task<Void, Never>
    }

    private let scope: PocketProgressScope
    private let pageCount: Int
    private let fetch: @MainActor (Int) async throws -> Data
    private let images = PocketImageRequests(maximumActiveRequests: 3, countLimit: 18, totalCostLimit: 64 * 1024 * 1024)
    private var readAhead: PocketReadAhead
    private var anchor: Int?
    private var direction = 1
    private var attempted: Set<Int> = []
    private var failedPages: Set<Int> = []
    private var prefetches: [Int: Prefetch] = [:]
    private var jumpTarget: Int?
    private var stopped = false

    init(scope: PocketProgressScope, pageCount: Int, readAhead: PocketReadAhead = .standard,
         fetch: @escaping @MainActor (Int) async throws -> Data) {
        self.scope = scope
        self.pageCount = pageCount
        self.readAhead = readAhead
        self.fetch = fetch
    }

    func page(_ number: Int) async throws -> PocketArtwork {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        guard number > 0, number <= pageCount else { throw KomgaConnectionError.pageUnavailable }
        if let anchor, abs(number - anchor) > 4 {
            jumpTarget = number
            updatePrefetches()
        }
        return .bytes(try await data(for: number, isPrefetch: false))
    }

    func didPresent(_ number: Int) {
        guard !stopped, number > 0, number <= pageCount, number != anchor || jumpTarget != nil else { return }
        if let anchor, anchor != number { direction = number > anchor ? 1 : -1 }
        anchor = number
        jumpTarget = nil
        updatePrefetches()
    }

    func setReadAhead(_ value: PocketReadAhead) {
        guard readAhead != value else { return }
        readAhead = value
        updatePrefetches()
    }

    func stop() {
        stopped = true
        updatePrefetches()
        images.reset()
    }

    private var upcoming: [Int] {
        let count = readAhead.rawValue
        guard !stopped, jumpTarget == nil, let anchor, count > 0 else { return [] }
        let offsets = [1, -1] + Array(2...count)
        return offsets.map { anchor + direction * $0 }.filter { $0 > 0 && $0 <= pageCount }
    }

    private func updatePrefetches() {
        let pages = upcoming
        let retained = Set(pages + (jumpTarget.map { [$0 - 1, $0, $0 + 1] } ?? []))
        attempted.formIntersection(retained)
        for page in Array(prefetches.keys) where stopped || readAhead == .off || !retained.contains(page) {
            prefetches.removeValue(forKey: page)?.task.cancel()
        }

        // At most two speculative requests leave one slot for the page the reader wants now.
        for page in pages where prefetches.count < 2 && !attempted.contains(page) && !failedPages.contains(page) {
            attempted.insert(page)
            guard !images.isCached(String(page), scope: scope) else { continue }
            let token = UUID()
            let task = Task(priority: .utility) { [weak self] in
                guard let self else { return }
                _ = try? await self.data(for: page, isPrefetch: true)
                self.prefetchFinished(page, token: token)
            }
            prefetches[page] = Prefetch(token: token, task: task)
        }
    }

    private func prefetchFinished(_ page: Int, token: UUID) {
        guard prefetches[page]?.token == token else { return }
        prefetches.removeValue(forKey: page)
        updatePrefetches()
    }

    private func data(for page: Int, isPrefetch: Bool) async throws -> Data {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        do {
            let bytes = try await images.data(for: String(page), scope: scope, isPrefetch: isPrefetch) { [fetch] in
                try await fetch(page)
            }
            failedPages.remove(page)
            return bytes
        } catch {
            try Task.checkCancellation()
            if !(error is CancellationError) { failedPages.insert(page) }
            throw error
        }
    }
}
