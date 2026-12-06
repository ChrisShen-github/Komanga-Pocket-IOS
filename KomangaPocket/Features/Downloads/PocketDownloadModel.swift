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
    typealias ChapterLoader = @MainActor (PocketChapter) async throws -> PocketChapter
    typealias PageLoader = @MainActor (PocketChapter, Int) async throws -> Data

    enum Status: Equatable {
        case queued
        case downloading
        case repairing
        case damaged
        case partial
        case paused
        case failed(String)
        case downloaded
        case outdated
        case legacy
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
    @ObservationIgnored private var chapterLoader: ChapterLoader?
    @ObservationIgnored private var pageLoader: PageLoader?
    @ObservationIgnored private var explicitDownloads: Set<String> = []
    private var isRestoring = false
    private var canTransfer = false
    private var waitForForeground = false
    private var failures: [String: String] = [:]
    private var removing: Set<String> = []
    private var unverifiedServerRevisions: Set<String> = []

    private(set) var items: [PocketOfflineDownload] = []
    private(set) var actionError: String?
    var canReadRemotely: Bool { canTransfer }
    var onlineReviewScope: PocketProgressScope? {
        canTransfer && items.contains(where: shouldReconcile) ? scope : nil
    }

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
        for intent in pending.values where intent.kind == .enqueue { intent.work.cancel() }
        previousTask?.cancel()
        task = nil
        activeBookID = nil
        activeRun = nil
        chapterLoader = nil
        pageLoader = nil
        pending.removeAll()
        explicitDownloads.removeAll()
        failures.removeAll()
        removing.removeAll()
        unverifiedServerRevisions.removeAll()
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

    func updateAvailability(scope: PocketProgressScope?, canTransfer: Bool,
                            loadChapter: @escaping ChapterLoader, loadPage: @escaping PageLoader) async {
        await activate(scope)
        guard !Task.isCancelled, self.scope == scope, scope != nil else { return }
        chapterLoader = loadChapter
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

    func status(for item: PocketOfflineDownload, currentChapter: PocketChapter? = nil) -> Status {
        if item.isObsolete { return .outdated }
        if item.isLegacy { return .legacy }
        if let currentChapter {
            if let revision = currentChapter.downloadRevision {
                if revision != item.revision || currentChapter.pageCount != item.chapter.pageCount { return .outdated }
            } else if item.isComplete {
                return .legacy
            }
        }
        if item.isComplete { return unverifiedServerRevisions.contains(item.id) ? .legacy : .downloaded }
        if pending[item.id]?.kind == .pause { return .paused }
        if activeBookID == item.id { return item.isDamaged ? .repairing : .downloading }
        if let message = failures[item.id] { return .failed(message) }
        if item.queuedAt != nil || pending[item.id]?.kind == .enqueue { return .queued }
        if item.isDamaged { return .damaged }
        return item.pagesSaved > 0 ? .partial : .paused
    }

    func isDownloaded(_ bookID: String) -> Bool {
        items.contains { $0.id == bookID && status(for: $0) == .downloaded }
    }

    func isDownloaded(_ chapter: PocketChapter) -> Bool {
        items.contains { $0.id == chapter.id && status(for: $0, currentChapter: chapter) == .downloaded }
    }

    func hasUnverifiedServerRevision(_ bookID: String) -> Bool {
        unverifiedServerRevisions.contains(bookID)
    }

    func isDownloading(_ bookID: String) -> Bool {
        if pending[bookID]?.kind == .pause { return false }
        if activeBookID == bookID || pending[bookID]?.kind == .enqueue { return true }
        guard let item = items.first(where: { $0.id == bookID }) else { return false }
        return status(for: item) == .queued
    }

    func download(_ manga: PocketManga, chapter: PocketChapter,
                  loadChapter: @escaping ChapterLoader, loadPage: @escaping PageLoader) {
        let bookID = chapter.id
        guard let scope, !removing.contains(bookID), pending[bookID] == nil,
              !isDownloaded(chapter), !isDownloading(bookID) else { return }
        guard chapter.usesImagePages, (1...10_000).contains(chapter.pageCount) else {
            actionError = PocketMediaError.unsupportedChapter.localizedDescription
            return
        }
        if chapterLoader == nil { chapterLoader = loadChapter }
        if pageLoader == nil { pageLoader = loadPage }
        waitForForeground = false
        failures.removeValue(forKey: bookID)
        explicitDownloads.insert(bookID)
        let selected = items.first { $0.id == bookID }
        let status = selected.map { self.status(for: $0, currentChapter: chapter) }
        let explicitlyReplacing = status == .outdated || status == .legacy
        let generation = self.generation
        let id = UUID()
        let work = Task { [weak self] in
            guard let self, self.generation == generation else { return }
            defer { finishIntent(id, bookID: bookID, generation: generation) }
            do {
                // A known chapter can be queued offline. The worker rechecks it before requesting any page.
                let checkedServer = canTransfer
                let current = checkedServer ? try await loadChapter(chapter) : chapter
                try Task.checkCancellation()
                guard self.generation == generation, pending[bookID]?.id == id else { return }
                guard current.id == bookID else { throw PocketMediaError.revisionUnavailable }
                guard current.downloadRevision != nil else {
                    if checkedServer, selected != nil { unverifiedServerRevisions.insert(bookID) }
                    throw PocketMediaError.revisionUnavailable
                }
                if let selected, selected.isLegacy || selected.isObsolete || !matchesVersion(selected, current) {
                    guard canTransfer, explicitlyReplacing else {
                        if canTransfer { try await markObsolete(selected, in: scope) }
                        throw PocketMediaError.revisionChanged
                    }
                }
                let entry = try await store.prepareDownload(manga, chapter: current, in: scope, enqueue: true)
                guard self.generation == generation, pending[bookID]?.id == id else { return }
                if checkedServer { unverifiedServerRevisions.remove(bookID) }
                if entry.isComplete { explicitDownloads.remove(bookID) }
                update(entry)
            } catch {
                if self.generation == generation, pending[bookID]?.id == id, !Task.isCancelled {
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
        preceding?.cancel()
        let transfer = activeBookID == bookID ? task : nil
        transfer?.cancel()
        explicitDownloads.remove(bookID)
        failures.removeValue(forKey: bookID)
        let generation = self.generation
        let id = UUID()
        let work = Task { [weak self] in
            await preceding?.value
            await transfer?.value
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
            unverifiedServerRevisions.remove(bookID)
        } catch {
            if self.generation == generation { actionError = error.localizedDescription }
        }
    }

    func clearActionError() {
        actionError = nil
    }

    func chapterForReading(_ item: PocketOfflineDownload, loadChapter: ChapterLoader) async -> PocketChapter? {
        guard let scope, isCurrent(item) else { return nil }
        let generation = self.generation
        guard canTransfer else { return item.chapter }
        do {
            let latest = try await loadChapter(item.chapter)
            guard !Task.isCancelled, self.generation == generation, isCurrent(item), latest.id == item.id else { return nil }
            await noteChapters([latest], in: scope)
            guard !Task.isCancelled, self.generation == generation, isCurrent(item) else { return nil }
            return latest
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled, self.generation == generation, isCurrent(item) else { return nil }
            if !canTransfer || (error as? KomgaConnectionError)?.isOfflineTransport == true { return item.chapter }
            actionError = error.localizedDescription
            return nil
        }
    }

    func reconcileDownloads(loadChapter: ChapterLoader) async {
        guard let scope = onlineReviewScope else { return }
        let generation = self.generation
        for item in items.filter(shouldReconcile) {
            guard !Task.isCancelled, canTransfer, self.generation == generation else { return }
            guard isCurrent(item), let latest = try? await loadChapter(item.chapter),
                  latest.id == item.id else { continue }
            guard !Task.isCancelled, canTransfer, self.generation == generation else { return }
            guard isCurrent(item) else { continue }
            await noteChapters([latest], in: scope)
        }
    }

    private func shouldReconcile(_ item: PocketOfflineDownload) -> Bool {
        item.isComplete && !item.isLegacy && !item.isObsolete
    }

    private func isCurrent(_ item: PocketOfflineDownload) -> Bool {
        !removing.contains(item.id) && items.contains { $0.id == item.id && $0.generation == item.generation }
    }

    func refreshItem(bookID: String, in scope: PocketProgressScope) async {
        guard self.scope == scope else { return }
        let generation = self.generation
        guard let entry = await store.download(bookID: bookID, in: scope),
              self.generation == generation else { return }
        applyReadHealth(entry, in: scope)
    }

    func applyReadHealth(_ item: PocketOfflineDownload, in scope: PocketProgressScope) {
        guard self.scope == scope, !removing.contains(item.id),
              let current = items.first(where: { $0.id == item.id }),
              current.generation == item.generation, current.updated <= item.updated else { return }
        update(item)
    }

    func noteChapters(_ chapters: [PocketChapter], in scope: PocketProgressScope) async {
        guard self.scope == scope else { return }
        let generation = self.generation
        for chapter in chapters {
            guard !Task.isCancelled, self.generation == generation else { return }
            guard let item = items.first(where: { $0.id == chapter.id }),
                  !item.isObsolete, !item.isLegacy else { continue }
            guard chapter.downloadRevision != nil else {
                unverifiedServerRevisions.insert(item.id)
                continue
            }
            unverifiedServerRevisions.remove(item.id)
            guard !matchesVersion(item, chapter) else { continue }
            try? await markObsolete(item, in: scope)
            if self.generation == generation, activeBookID == item.id,
               items.contains(where: { $0.id == item.id && $0.generation == item.generation && $0.isObsolete }) {
                task?.cancel()
            }
        }
    }

    private func finishIntent(_ id: UUID, bookID: String, generation: UUID) {
        guard self.generation == generation, pending[bookID]?.id == id else { return }
        pending.removeValue(forKey: bookID)
        startNext()
    }

    private func startNext() {
        guard task == nil, !isRestoring, !waitForForeground, canTransfer, let scope, let chapterLoader, let pageLoader,
              let next = items.filter({
                  !$0.isComplete && !$0.isObsolete && !$0.isLegacy && $0.queuedAt != nil && failures[$0.id] == nil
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
                let stored = await store.download(bookID: next.id, in: scope)
                try Task.checkCancellation()
                guard self.generation == generation else { return }
                guard var entry = stored else {
                    items.removeAll { $0.id == next.id && $0.generation == next.generation }
                    return
                }
                update(entry)
                guard !entry.isComplete, entry.generation == next.generation, entry.queuedAt != nil,
                      !entry.isObsolete, !entry.isLegacy, let storageGeneration = entry.generation else { return }
                // This check pins the first page. Each post-response check also brackets the next request.
                guard try await validateVersion(entry, loadChapter: chapterLoader, in: scope) else { return }
                executionID = execution?.begin(
                    totalPages: entry.chapter.pageCount, completedPages: entry.pagesSaved,
                    allowsContinuedProcessing: explicit
                ) { [weak self] in
                    guard let self, activeRun == run else { return }
                    waitForForeground = true
                    task?.cancel()
                }
                while !entry.isComplete, entry.queuedAt != nil, let page = entry.nextMissingPage {
                    try Task.checkCancellation()
                    let bytes = try await pageLoader(entry.chapter, page)
                    try Task.checkCancellation()
                    guard try await validateVersion(entry, loadChapter: chapterLoader, in: scope) else { return }
                    entry = try await store.savePage(bytes, number: page, bookID: next.id,
                                                     generation: storageGeneration, in: scope)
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
                await refreshItem(bookID: next.id, in: scope)
                guard self.generation == generation, !Task.isCancelled else { return }
                failures[next.id] = error.localizedDescription
            }
        }
    }

    private func matchesVersion(_ item: PocketOfflineDownload, _ chapter: PocketChapter) -> Bool {
        guard let revision = chapter.downloadRevision else { return false }
        return chapter.id == item.id && chapter.pageCount == item.chapter.pageCount && revision == item.revision
    }

    private func validateVersion(_ item: PocketOfflineDownload, loadChapter: ChapterLoader,
                                 in scope: PocketProgressScope) async throws -> Bool {
        let current = try await loadChapter(item.chapter)
        try Task.checkCancellation()
        guard current.id == item.id else { throw PocketMediaError.revisionUnavailable }
        guard current.downloadRevision != nil else {
            unverifiedServerRevisions.insert(item.id)
            throw PocketMediaError.revisionUnavailable
        }
        unverifiedServerRevisions.remove(item.id)
        guard matchesVersion(item, current) else {
            try await markObsolete(item, in: scope)
            return false
        }
        return true
    }

    private func markObsolete(_ item: PocketOfflineDownload, in scope: PocketProgressScope) async throws {
        let generation = self.generation
        guard self.scope == scope, let storageGeneration = item.generation,
              let marked = try await store.markDownloadObsolete(bookID: item.id, generation: storageGeneration, in: scope),
              self.generation == generation else { return }
        applyReadHealth(marked, in: scope)
    }

    private func update(_ item: PocketOfflineDownload) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.insert(item, at: 0)
        }
    }
}
