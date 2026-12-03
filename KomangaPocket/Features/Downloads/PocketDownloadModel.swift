import Foundation
import Observation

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

    private struct Job {
        let manga: PocketManga
        let chapter: PocketChapter
        let loadPage: PageLoader
    }

    private let store: PocketMediaStore
    private var scope: PocketProgressScope?
    private var generation = UUID()
    private var queue: [Job] = []
    private var activeBookID: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    private var failures: [String: String] = [:]
    private var removing: Set<String> = []

    private(set) var items: [PocketOfflineDownload] = []
    private(set) var actionError: String?

    init(store: PocketMediaStore = .shared) {
        self.store = store
    }

    func activate(_ scope: PocketProgressScope?) async {
        guard self.scope != scope else { return }
        task?.cancel()
        task = nil
        activeBookID = nil
        queue.removeAll()
        failures.removeAll()
        removing.removeAll()
        items.removeAll()
        actionError = nil
        let generation = UUID()
        self.generation = generation
        self.scope = scope
        guard let scope else { return }
        let saved = await store.downloads(in: scope)
        guard self.generation == generation else { return }
        for entry in saved where !items.contains(where: { $0.id == entry.id }) {
            items.append(entry)
        }
        items.sort { $0.updated > $1.updated }
    }

    func status(for item: PocketOfflineDownload) -> Status {
        if item.isComplete { return .downloaded }
        if activeBookID == item.id { return .downloading }
        if queue.contains(where: { $0.chapter.id == item.id }) { return .queued }
        if let message = failures[item.id] { return .failed(message) }
        return .paused
    }

    func isDownloaded(_ bookID: String) -> Bool {
        items.contains { $0.id == bookID && $0.isComplete }
    }

    func isDownloading(_ bookID: String) -> Bool {
        activeBookID == bookID || queue.contains { $0.chapter.id == bookID }
    }

    func download(_ manga: PocketManga, chapter: PocketChapter, loadPage: @escaping PageLoader) {
        guard scope != nil, !removing.contains(chapter.id), !isDownloaded(chapter.id),
              !isDownloading(chapter.id) else { return }
        guard !chapter.isEPUB, (1...10_000).contains(chapter.pageCount) else {
            actionError = PocketMediaError.unsupportedChapter.localizedDescription
            return
        }
        if !items.contains(where: { $0.id == chapter.id }) {
            update(PocketOfflineDownload(manga: manga, chapter: chapter, pagesSaved: 0,
                                         bytes: 0, isComplete: false, updated: .now))
        }
        failures.removeValue(forKey: chapter.id)
        queue.append(Job(manga: manga, chapter: chapter, loadPage: loadPage))
        startNext()
    }

    func pause(_ bookID: String) {
        queue.removeAll { $0.chapter.id == bookID }
        if activeBookID == bookID { task?.cancel() }
    }

    func remove(_ bookID: String) async {
        guard let scope, removing.insert(bookID).inserted else { return }
        let generation = self.generation
        defer {
            if self.generation == generation { removing.remove(bookID) }
        }
        pause(bookID)
        if activeBookID == bookID { await task?.value }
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

    private func startNext() {
        guard task == nil, let scope, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        let generation = self.generation
        activeBookID = job.chapter.id
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                var entry = try await store.prepareDownload(job.manga, chapter: job.chapter, in: scope)
                try Task.checkCancellation()
                guard self.generation == generation else { return }
                update(entry)
                while !entry.isComplete, entry.pagesSaved < job.chapter.pageCount {
                    try Task.checkCancellation()
                    let page = entry.pagesSaved + 1
                    let bytes = try await job.loadPage(job.chapter, page)
                    try Task.checkCancellation()
                    entry = try await store.savePage(bytes, number: page, bookID: job.chapter.id, in: scope)
                    try Task.checkCancellation()
                    guard self.generation == generation else { return }
                    update(entry)
                }
            } catch is CancellationError {
                // Persisted pages remain available to the next attempt.
            } catch {
                if self.generation == generation {
                    failures[job.chapter.id] = error.localizedDescription
                }
            }
            guard self.generation == generation else { return }
            activeBookID = nil
            task = nil
            startNext()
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
