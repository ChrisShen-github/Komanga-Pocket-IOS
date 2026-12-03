import Foundation
import Observation

@MainActor
protocol PocketDownloadExecuting {
    func begin(totalPages: Int, completedPages: Int, allowsContinuedProcessing: Bool,
               onExpiration: @escaping @MainActor () -> Void) -> UUID
    func update(_ id: UUID, completedPages: Int)
    func finish(_ id: UUID, success: Bool)
}

@MainActor
@Observable
final class PocketDownloadModel {
    typealias PageLoader = @MainActor (PocketChapter, Int) async throws -> Data

    enum Status: Equatable {
        case queued
        case downloading
        case paused
        case failed(String)
        case downloaded
    }

    private enum IntentKind { case enqueue, pause }

    private struct PendingIntent {
        let id: UUID
        let kind: IntentKind
        let work: Task<Void, Never>
    }

    private let store: PocketMediaStore
    @ObservationIgnored private let execution: (any PocketDownloadExecuting)?
    private var scope: PocketProgressScope?
    private var generation = UUID()
    private var pending: [String: PendingIntent] = [:]
    private var activeBookID: String?
    @ObservationIgnored private var activeRun: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var settlingScope: Task<Void, Never>?
    @ObservationIgnored private var pageLoader: PageLoader?
    @ObservationIgnored private var explicitDownloads: Set<String> = []
    private var isRestoring = false
    private var canTransfer = false
    private var waitForForeground = false
    private var failures: [String: String] = [:]
    private var removing: Set<String> = []

    private(set) var items: [PocketOfflineDownload] = []
    private(set) var actionError: String?

    init(store: PocketMediaStore = .shared, execution: (any PocketDownloadExecuting)? = nil) {
        self.store = store
        self.execution = execution
    }

    func activate(_ scope: PocketProgressScope?) async {
        guard self.scope != scope else {
            await settlingScope?.value
            return
        }
        let previousSettlement = settlingScope
        let previousTask = task
        let previousIntents = pending.values.map(\.work)
        previousTask?.cancel()
        task = nil
        activeBookID = nil
        activeRun = nil
        pageLoader = nil
        pending.removeAll()
        explicitDownloads.removeAll()
        failures.removeAll()
        removing.removeAll()
        items.removeAll()
        actionError = nil
        canTransfer = false
        waitForForeground = false
        isRestoring = scope != nil
        let generation = UUID()
        self.generation = generation
        self.scope = scope

        let settlement = Task {
            await previousSettlement?.value
            for intent in previousIntents { await intent.value }
            await previousTask?.value
        }
        settlingScope = settlement
        await settlement.value
        guard self.generation == generation else { return }
        settlingScope = nil
        guard let scope else { return }
        let saved = await store.downloads(in: scope)
        guard self.generation == generation else { return }
        for entry in saved where !items.contains(where: { $0.id == entry.id }) {
            items.append(entry)
        }
        items.sort { $0.updated > $1.updated }
        isRestoring = false
        startNext()
    }

    func updateAvailability(scope: PocketProgressScope?, canTransfer: Bool, loadPage: @escaping PageLoader) async {
        await activate(scope)
        guard !Task.isCancelled, self.scope == scope, scope != nil else { return }
        pageLoader = loadPage
        let reconnected = canTransfer && !self.canTransfer
        self.canTransfer = canTransfer
        if reconnected { failures.removeAll() }
        if canTransfer {
            startNext()
        } else {
            task?.cancel()
        }
    }

    func resumeAfterForeground() {
        waitForForeground = false
        failures.removeAll()
        startNext()
    }

    func status(for item: PocketOfflineDownload) -> Status {
        if item.isComplete { return .downloaded }
        if pending[item.id]?.kind == .pause { return .paused }
        if activeBookID == item.id { return .downloading }
        if let message = failures[item.id] { return .failed(message) }
        if item.queuedAt != nil || pending[item.id]?.kind == .enqueue { return .queued }
        return .paused
    }

    func isDownloaded(_ bookID: String) -> Bool {
        items.contains { $0.id == bookID && $0.isComplete }
    }

    func isDownloading(_ bookID: String) -> Bool {
        if pending[bookID]?.kind == .pause { return false }
        if activeBookID == bookID || pending[bookID]?.kind == .enqueue { return true }
        guard let item = items.first(where: { $0.id == bookID }) else { return false }
        return status(for: item) == .queued
    }

    func download(_ manga: PocketManga, chapter: PocketChapter, loadPage: @escaping PageLoader) {
        let bookID = chapter.id
        guard let scope, !removing.contains(bookID), pending[bookID] == nil,
              !isDownloaded(bookID), !isDownloading(bookID) else { return }
        guard !chapter.isEPUB, (1...10_000).contains(chapter.pageCount) else {
            actionError = PocketMediaError.unsupportedChapter.localizedDescription
            return
        }
        if pageLoader == nil { pageLoader = loadPage }
        waitForForeground = false
        failures.removeValue(forKey: bookID)
        explicitDownloads.insert(bookID)
        let generation = self.generation
        let id = UUID()
        let work = Task { [weak self] in
            guard let self, self.generation == generation else { return }
            defer { finishIntent(id, bookID: bookID, generation: generation) }
            do {
                let entry = try await store.prepareDownload(manga, chapter: chapter, in: scope, enqueue: true)
                guard self.generation == generation else { return }
                update(entry)
            } catch {
                if self.generation == generation {
                    explicitDownloads.remove(bookID)
                    actionError = error.localizedDescription
                }
            }
        }
        pending[bookID] = PendingIntent(id: id, kind: .enqueue, work: work)
    }

    func pause(_ bookID: String) {
        guard let scope, pending[bookID]?.kind != .pause else { return }
        let preceding = pending[bookID]?.work
        if activeBookID == bookID { task?.cancel() }
        explicitDownloads.remove(bookID)
        failures.removeValue(forKey: bookID)
        let generation = self.generation
        let id = UUID()
        let work = Task { [weak self] in
            await preceding?.value
            guard let self else { return }
            defer { finishIntent(id, bookID: bookID, generation: generation) }
            do {
                let entry = try await store.pauseDownload(bookID: bookID, in: scope)
                if self.generation == generation, let entry { update(entry) }
            } catch {
                if self.generation == generation {
                    failures[bookID] = error.localizedDescription
                    actionError = error.localizedDescription
                }
            }
        }
        pending[bookID] = PendingIntent(id: id, kind: .pause, work: work)
    }

    func remove(_ bookID: String) async {
        guard let scope, removing.insert(bookID).inserted else { return }
        let generation = self.generation
        defer {
            if self.generation == generation { removing.remove(bookID) }
        }
        pause(bookID)
        let intent = pending[bookID]?.work
        let transfer = activeBookID == bookID ? task : nil
        await intent?.value
        await transfer?.value
        guard self.generation == generation else { return }
        do {
            try await store.removeDownload(bookID, in: scope)
            guard self.generation == generation else { return }
            items.removeAll { $0.id == bookID }
            failures.removeValue(forKey: bookID)
        } catch {
            if self.generation == generation { actionError = error.localizedDescription }
        }
    }

    func clearActionError() {
        actionError = nil
    }

    private func finishIntent(_ id: UUID, bookID: String, generation: UUID) {
        guard self.generation == generation, pending[bookID]?.id == id else { return }
        pending.removeValue(forKey: bookID)
        startNext()
    }

    private func startNext() {
        guard task == nil, !isRestoring, !waitForForeground, canTransfer, let scope, let pageLoader,
              let next = items.filter({
                  !$0.isComplete && $0.queuedAt != nil && failures[$0.id] == nil
                      && pending[$0.id] == nil && !removing.contains($0.id)
              }).min(by: { ($0.queuedAt ?? .distantFuture) < ($1.queuedAt ?? .distantFuture) }) else { return }

        let generation = self.generation
        let run = UUID()
        let explicit = explicitDownloads.remove(next.id) != nil
        activeRun = run
        activeBookID = next.id
        task = Task { [weak self] in
            guard let self else { return }
            var complete = false
            var executionID: UUID?
            defer {
                if let executionID { execution?.finish(executionID, success: complete) }
                if activeRun == run {
                    activeRun = nil
                    activeBookID = nil
                    task = nil
                    startNext()
                }
            }
            do {
                try Task.checkCancellation()
                executionID = execution?.begin(
                    totalPages: next.chapter.pageCount, completedPages: next.pagesSaved,
                    allowsContinuedProcessing: explicit
                ) { [weak self] in
                    guard let self, activeRun == run else { return }
                    waitForForeground = true
                    task?.cancel()
                }
                var entry = try await store.prepareDownload(next.manga, chapter: next.chapter, in: scope)
                try Task.checkCancellation()
                guard self.generation == generation else { return }
                update(entry)
                while !entry.isComplete, entry.queuedAt != nil, entry.pagesSaved < next.chapter.pageCount {
                    try Task.checkCancellation()
                    let page = entry.pagesSaved + 1
                    let bytes = try await pageLoader(next.chapter, page)
                    try Task.checkCancellation()
                    entry = try await store.savePage(bytes, number: page, bookID: next.id, in: scope)
                    try Task.checkCancellation()
                    guard self.generation == generation else { return }
                    update(entry)
                    if let executionID { execution?.update(executionID, completedPages: entry.pagesSaved) }
                }
                complete = entry.isComplete
            } catch is CancellationError {
                // The queue and received pages are already durable.
            } catch {
                guard self.generation == generation, !Task.isCancelled else { return }
                failures[next.id] = error.localizedDescription
            }
        }
    }

    private func update(_ item: PocketOfflineDownload) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.insert(item, at: 0)
        }
    }
}
