import CryptoKit
import Foundation

@main
struct OfflineQueueChecks {
    @MainActor
    static func main() async throws {
        let scope = PocketProgressScope(server: URL(string: "https://offline-check.invalid")!, accountID: UUID().uuidString)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("komanga-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PocketMediaStore(storageRoot: root)
        let image = try Data(contentsOf: URL(filePath: "KomangaPocket/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
        let manga = PocketManga(id: "offline-series", title: "Offline check", author: "", summary: "", libraryName: "Test",
                                cover: .coverReference("offline-series"), featured: nil)
        try await checkResumption(store: store, root: root, scope: scope, manga: manga, image: image)
        try await checkPause(store: store, root: root, scope: scope, manga: manga, image: image)
        try await checkReadingCompletedDownload(store: store, scope: scope, manga: manga, image: image)
        try await checkVersionChangeAfterRestart(store: store, root: root, scope: scope, manga: manga, image: image)
        try await checkMidTransferVersionChange(store: store, scope: scope, manga: manga, image: image)
        try await checkRepair(store: store, root: root, scope: scope, manga: manga, image: image)
        try await checkFailure(store: store, scope: scope, manga: manga, image: image)
        print("Offline download queue passed persisted enqueue, reopening at the missing page, pause, and removal checks.")
    }

    @MainActor
    private static func checkReadingCompletedDownload(
        store: PocketMediaStore, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let old = Self.chapter("finished-open")
        var new = old
        new.fileHash = String(repeating: "b", count: 64)
        let prepared = try await store.prepareDownload(manga, chapter: old, in: scope)
        let token = try generation(of: prepared)
        for page in 1...old.pageCount {
            _ = try await store.savePage(image, number: page, bookID: old.id, generation: token, in: scope)
        }
        let source = PageSource(image: image)
        source.latestChapter = new
        let model = PocketDownloadModel(store: store)
        await model.updateAvailability(scope: scope, canTransfer: false, loadChapter: source.resolve, loadPage: source.load)
        guard let item = model.items.first(where: { $0.id == old.id }), item.isComplete else {
            preconditionFailure("A completed download must be present before opening it.")
        }
        let offline = await model.chapterForReading(item, loadChapter: source.resolve)
        precondition(offline?.downloadRevision == old.downloadRevision, "Offline reading must retain the saved version.")

        await model.updateAvailability(scope: scope, canTransfer: true, loadChapter: source.resolve, loadPage: source.load)
        let denied = await model.chapterForReading(item) { _ in throw KomgaConnectionError.contentForbidden }
        precondition(denied == nil && model.actionError != nil,
                     "A server denial must not silently fall back to the old chapter.")
        model.clearActionError()
        let timedOut = await model.chapterForReading(item) { _ in throw KomgaConnectionError.timeout }
        precondition(timedOut?.downloadRevision == old.downloadRevision && model.actionError == nil,
                     "An unreachable server should still allow opening the saved chapter.")
        var unknown = new
        unknown.fileHash = nil
        unknown.fileLastModified = nil
        source.latestChapter = unknown
        let unresolved = await model.chapterForReading(item, loadChapter: source.resolve)
        precondition(unresolved?.id == old.id && unresolved?.downloadRevision == nil,
                     "A valid metadata response without a revision must not silently inherit an old revision.")
        source.latestChapter = new
        let online = await model.chapterForReading(item, loadChapter: source.resolve)
        let persisted = await store.download(bookID: old.id, in: scope)
        let savedPage = await store.downloadedPage(1, bookID: old.id, in: scope)
        precondition(online?.downloadRevision == new.downloadRevision
                     && persisted?.isObsolete == true && persisted?.generation == token
                     && persisted?.isComplete == false && persisted?.pagesSaved == old.pageCount && savedPage == image,
                     "Opening a completed old download online must expose the authoritative version and retain saved files.")
        precondition(source.requests.isEmpty && !model.isDownloaded(new))
        await model.activate(nil)
        print("QA-02A Downloads screen passed: the completed copy remains readable offline and is outdated against new online metadata.")
    }

    @MainActor
    private static func checkResumption(
        store: PocketMediaStore, root: URL, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let chapter = Self.chapter("resume")
        let firstLoader = PageSource(image: image, holdPage: 2)
        let original = PocketDownloadModel(store: store)
        await original.updateAvailability(scope: scope, canTransfer: false, loadChapter: firstLoader.resolve, loadPage: firstLoader.load)
        original.download(manga, chapter: chapter, loadChapter: firstLoader.resolve, loadPage: firstLoader.load)
        original.download(manga, chapter: chapter, loadChapter: firstLoader.resolve, loadPage: firstLoader.load)
        try await waitUntil("Enqueue must survive before a request or a downloaded page exists.") {
            await store.downloads(in: scope).contains { $0.id == chapter.id && $0.queuedAt != nil && $0.pagesSaved == 0 }
        }
        precondition(firstLoader.requests.isEmpty)

        await original.updateAvailability(scope: scope, canTransfer: true, loadChapter: firstLoader.resolve, loadPage: firstLoader.load)
        try await waitUntil("The queue must start once a connection becomes available.") { firstLoader.requests == [1, 2] }
        original.download(manga, chapter: chapter, loadChapter: firstLoader.resolve, loadPage: firstLoader.load)
        let saved = await store.downloads(in: scope).first { $0.id == chapter.id }
        precondition(saved?.pagesSaved == 1 && saved?.queuedAt != nil && firstLoader.requests == [1, 2])
        await original.activate(nil)

        let secondLoader = PageSource(image: image)
        let restartedStore = PocketMediaStore(storageRoot: root)
        let reopened = PocketDownloadModel(store: restartedStore)
        await reopened.updateAvailability(scope: scope, canTransfer: true, loadChapter: secondLoader.resolve, loadPage: secondLoader.load)
        try await waitUntil("Reopening must automatically complete the pending chapter.") { reopened.isDownloaded(chapter.id) }
        precondition(secondLoader.requests == [2, 3], "A verified page must be reused after reopening.")
        let ready = await restartedStore.downloadedPage(3, bookID: chapter.id, in: scope)
        precondition(ready == image)
        reopened.download(manga, chapter: chapter, loadChapter: secondLoader.resolve, loadPage: secondLoader.load)
        reopened.resumeAfterForeground()
        precondition(secondLoader.requests == [2, 3], "Duplicate enqueues must not refetch verified pages.")
        await reopened.activate(nil)
    }

    @MainActor
    private static func checkPause(
        store: PocketMediaStore, root: URL, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let chapter = Self.chapter("pause")
        let previouslyPaused = Self.chapter("previously-paused")
        let prepared = try await store.prepareDownload(manga, chapter: previouslyPaused, in: scope)
        _ = try await store.savePage(image, number: 1, bookID: previouslyPaused.id, generation: generation(of: prepared), in: scope)

        let loader = PageSource(image: image, holdPage: 1)
        let original = PocketDownloadModel(store: store)
        await original.updateAvailability(scope: scope, canTransfer: false, loadChapter: loader.resolve, loadPage: loader.load)
        original.download(manga, chapter: chapter, loadChapter: loader.resolve, loadPage: loader.load)
        try await waitUntil("The pending job should have a durable queue entry.") {
            await store.downloads(in: scope).contains { $0.id == chapter.id && $0.queuedAt != nil }
        }
        original.pause(chapter.id)
        try await waitUntil("A manual pause should remain stored.") {
            await store.downloads(in: scope).contains { $0.id == chapter.id && $0.queuedAt == nil }
        }
        await original.activate(nil)

        let restartedStore = PocketMediaStore(storageRoot: root)
        let reopened = PocketDownloadModel(store: restartedStore)
        await reopened.updateAvailability(scope: scope, canTransfer: true, loadChapter: loader.resolve, loadPage: loader.load)
        precondition(reopened.items.contains { $0.id == chapter.id } && reopened.items.contains { $0.id == previouslyPaused.id })
        precondition(!reopened.isDownloading(chapter.id) && !reopened.isDownloading(previouslyPaused.id))
        await reopened.remove(chapter.id)
        let persisted = await restartedStore.downloads(in: scope).map(\.id)
        precondition(!persisted.contains(chapter.id) && persisted.contains(previouslyPaused.id) && loader.requests.isEmpty)
        await reopened.activate(nil)
    }

    @MainActor
    private static func checkVersionChangeAfterRestart(
        store: PocketMediaStore, root: URL, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let old = chapter("replacement")
        var new = old
        new.fileHash = String(repeating: "b", count: 64)
        let replacementPage = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAH0lEQVR4AQEUAOv/AClG4SlG4SlG4QApRuEpRuEpRuFKhAfh3/hJowAAAABJRU5ErkJggg==")!
        let prepared = try await store.prepareDownload(manga, chapter: old, in: scope, enqueue: true)
        let oldGeneration = try generation(of: prepared)
        _ = try await store.savePage(image, number: 1, bookID: old.id, generation: oldGeneration, in: scope)

        let restartedStore = PocketMediaStore(storageRoot: root)
        let updatedSource = PageSource(image: replacementPage)
        updatedSource.latestChapter = new
        let restarted = PocketDownloadModel(store: restartedStore)
        await restarted.updateAvailability(scope: scope, canTransfer: true,
                                           loadChapter: updatedSource.resolve, loadPage: updatedSource.load)
        try await waitUntil("Restoring the pending job must detect the changed remote revision and stop the old generation.") {
            guard let item = restarted.items.first(where: { $0.id == old.id }) else { return false }
            return item.isObsolete && item.queuedAt == nil
        }
        let oldRecord = await restartedStore.download(bookID: old.id, in: scope)
        precondition(oldRecord?.generation == oldGeneration && oldRecord?.pagesSaved == 1 && updatedSource.requests.isEmpty)
        precondition(!restarted.isDownloaded(old.id) && !restarted.isDownloading(old.id))

        restarted.download(manga, chapter: new, loadChapter: updatedSource.resolve, loadPage: updatedSource.load)
        try await waitUntil("An explicit replacement must fetch all pages as a single new generation.") {
            restarted.isDownloaded(new.id)
        }
        let fresh = await restartedStore.download(bookID: new.id, in: scope)
        let firstPage = await restartedStore.downloadedPage(1, bookID: new.id, in: scope, expectedRevision: new.downloadRevision)
        precondition(updatedSource.requests == [1, 2, 3] && fresh?.generation != oldGeneration
                     && fresh?.revision == new.downloadRevision && firstPage == replacementPage)
        var later = new
        later.fileHash = String(repeating: "d", count: 64)
        if let complete = restarted.items.first(where: { $0.id == new.id }) {
            precondition(restarted.status(for: complete, currentChapter: later) == .outdated
                         && !restarted.isDownloaded(later),
                         "A completed download must not represent a newly displayed server chapter with a different revision.")
        } else {
            preconditionFailure("Expected the newly completed download in the queue.")
        }
        await restarted.activate(nil)
        print("QA-02B queue restart passed: obsolete work pauses and explicit replacement requests page 1 again.")
    }

    @MainActor
    private static func checkMidTransferVersionChange(
        store: PocketMediaStore, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let old = chapter("inflight")
        var new = old
        new.fileHash = String(repeating: "c", count: 64)
        let loader = PageSource(image: image, holdPage: 2)
        let model = PocketDownloadModel(store: store)
        await model.updateAvailability(scope: scope, canTransfer: true, loadChapter: loader.resolve, loadPage: loader.load)
        model.download(manga, chapter: old, loadChapter: loader.resolve, loadPage: loader.load)
        try await waitUntil("The first page must commit while the second request is still in flight.") {
            loader.requests == [1, 2]
        }
        loader.latestChapter = new
        loader.release()
        try await waitUntil("A revision change while awaiting the next page must be detected before storing its bytes.") {
            model.items.contains { $0.id == old.id && $0.isObsolete && $0.queuedAt == nil }
        }
        let persisted = await store.download(bookID: old.id, in: scope)
        let secondPage = await store.downloadedPage(2, bookID: old.id, in: scope)
        precondition(persisted?.pagesSaved == 1 && persisted?.isComplete == false && secondPage == nil)
        precondition(loader.requests == [1, 2], "The obsolete task must not proceed to page 3.")
        await model.activate(nil)
        print("QA-02B in-flight change passed: the response received across a version change is discarded.")
    }

    @MainActor
    private static func checkRepair(
        store: PocketMediaStore, root: URL, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let chapter = Self.chapter("repair")
        let prepared = try await store.prepareDownload(manga, chapter: chapter, in: scope)
        let token = try generation(of: prepared)
        for page in 1...chapter.pageCount {
            _ = try await store.savePage(image, number: page, bookID: chapter.id, generation: token, in: scope)
        }
        func hash(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let page = root.appendingPathComponent("KomangaPocketDownloads.v1")
            .appendingPathComponent("\(hash(scope.server.absoluteString))-\(hash(scope.accountID))")
            .appendingPathComponent(hash(chapter.id))
            .appendingPathComponent("generations").appendingPathComponent(token.uuidString)
            .appendingPathComponent("2.page")
        try Data(repeating: 0x58, count: image.count).write(to: page, options: .atomic)
        let rejected = await store.downloadedPage(2, bookID: chapter.id, in: scope)
        precondition(rejected == nil)
        let model = PocketDownloadModel(store: store)
        let loader = PageSource(image: image, holdPage: 2)
        await model.updateAvailability(scope: scope, canTransfer: true, loadChapter: loader.resolve, loadPage: loader.load)
        guard let damaged = model.items.first(where: { $0.id == chapter.id }),
              case .damaged = model.status(for: damaged) else {
            preconditionFailure("A chapter with a known bad page must expose its damaged status.")
        }
        model.download(manga, chapter: chapter, loadChapter: loader.resolve, loadPage: loader.load)
        try await waitUntil("The active repair must request the damaged page only and expose its repair state.") {
            guard let item = model.items.first(where: { $0.id == chapter.id }),
                  case .repairing = model.status(for: item) else { return false }
            return loader.requests == [2]
        }
        loader.release()
        try await waitUntil("The repair must restore the chapter to the downloaded state.") { model.isDownloaded(chapter.id) }
        let repaired = await store.download(bookID: chapter.id, in: scope)
        let repairedPage = await store.downloadedPage(2, bookID: chapter.id, in: scope)
        precondition(repaired?.generation == token && repairedPage == image && loader.requests == [2])
        await model.activate(nil)
        print("QA-01 queue repair passed: only the damaged page is requested and the existing generation becomes complete.")
    }

    private static func generation(of item: PocketOfflineDownload) throws -> UUID {
        guard let generation = item.generation else { throw QueueFixtureError.missingGeneration }
        return generation
    }

    @MainActor
    private static func checkFailure(
        store: PocketMediaStore, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let chapter = chapter("failed")
        let source = PageSource(image: image)
        source.failingPage = 2
        let model = PocketDownloadModel(store: store)
        await model.updateAvailability(scope: scope, canTransfer: true, loadChapter: source.resolve, loadPage: source.load)
        model.download(manga, chapter: chapter, loadChapter: source.resolve, loadPage: source.load)
        try await waitUntil("A failed requested page must expose a distinct failed queue status.") {
            guard let item = model.items.first(where: { $0.id == chapter.id }),
                  case .failed = model.status(for: item) else { return false }
            return item.pagesSaved == 1 && !item.isComplete
        }
        let healthyPage = await store.downloadedPage(1, bookID: chapter.id, in: scope)
        precondition(healthyPage == image && source.requests == [1, 2])
        await model.activate(nil)
        print("Failed queue state remains distinct and preserves the previously committed page.")
    }

    private enum QueueFixtureError: Error {
        case missingGeneration
    }

    private static func chapter(_ id: String) -> PocketChapter {
        PocketChapter(id: id, title: "Chapter", pageCount: 3, currentPage: nil, isRead: false,
                      fileLastModified: "2026-01-01T00:00:00Z", fileSizeBytes: 320,
                      fileHash: String(repeating: "a", count: 64))
    }

    @MainActor
    private static func waitUntil(_ message: String, condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        if !(await condition()) { preconditionFailure(message) }
    }
}

@MainActor
private final class PageSource {
    let image: Data
    private var holdPage: Int?
    var latestChapter: PocketChapter?
    var failingPage: Int?
    private(set) var requests: [Int] = []

    init(image: Data, holdPage: Int? = nil) {
        self.image = image
        self.holdPage = holdPage
    }

    func load(_ chapter: PocketChapter, _ page: Int) async throws -> Data {
        requests.append(page)
        while page == holdPage { try await Task.sleep(for: .milliseconds(15)) }
        if page == failingPage { throw CocoaError(.fileReadUnknown) }
        return image
    }

    func resolve(_ chapter: PocketChapter) async throws -> PocketChapter {
        guard let latestChapter, latestChapter.id == chapter.id else { return chapter }
        return latestChapter
    }

    func release() {
        holdPage = nil
    }
}
