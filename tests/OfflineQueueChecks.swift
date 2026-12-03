import Foundation

@main
struct OfflineQueueChecks {
    @MainActor
    static func main() async throws {
        let scope = PocketProgressScope(server: URL(string: "https://offline-check.invalid")!, accountID: UUID().uuidString)
        let store = PocketMediaStore()
        let image = try Data(contentsOf: URL(filePath: "KomangaPocket/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
        let manga = PocketManga(id: "offline-series", title: "Offline check", author: "", summary: "", libraryName: "Test",
                                cover: .coverReference("offline-series"), featured: nil)
        do {
            try await checkResumption(store: store, scope: scope, manga: manga, image: image)
            try await checkPause(store: store, scope: scope, manga: manga, image: image)
            try await store.removeAccount(in: scope)
        } catch {
            try? await store.removeAccount(in: scope)
            throw error
        }
        print("Offline download queue passed persisted enqueue, reopening at the missing page, pause, and removal checks.")
    }

    @MainActor
    private static func checkResumption(
        store: PocketMediaStore, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let chapter = Self.chapter("resume")
        let firstLoader = PageSource(image: image, holdPage: 2)
        let original = PocketDownloadModel(store: store)
        await original.updateAvailability(scope: scope, canTransfer: false, loadPage: firstLoader.load)
        original.download(manga, chapter: chapter, loadPage: firstLoader.load)
        try await waitUntil("Enqueue must survive before a request or a downloaded page exists.") {
            await store.downloads(in: scope).contains { $0.id == chapter.id && $0.queuedAt != nil && $0.pagesSaved == 0 }
        }
        precondition(firstLoader.requests.isEmpty)

        await original.updateAvailability(scope: scope, canTransfer: true, loadPage: firstLoader.load)
        try await waitUntil("The queue must start once a connection becomes available.") { firstLoader.requests == [1, 2] }
        let saved = await store.downloads(in: scope).first { $0.id == chapter.id }
        precondition(saved?.pagesSaved == 1 && saved?.queuedAt != nil)
        await original.activate(nil)

        let secondLoader = PageSource(image: image)
        let reopened = PocketDownloadModel(store: store)
        await reopened.updateAvailability(scope: scope, canTransfer: true, loadPage: secondLoader.load)
        try await waitUntil("Reopening must automatically complete the pending chapter.") { reopened.isDownloaded(chapter.id) }
        precondition(secondLoader.requests == [2, 3], "A verified page must be reused after reopening.")
        let ready = await store.downloadedPage(3, bookID: chapter.id, in: scope)
        precondition(ready == image)
        await reopened.activate(nil)
    }

    @MainActor
    private static func checkPause(
        store: PocketMediaStore, scope: PocketProgressScope, manga: PocketManga, image: Data
    ) async throws {
        let chapter = Self.chapter("pause")
        let legacy = Self.chapter("legacy")
        _ = try await store.prepareDownload(manga, chapter: legacy, in: scope)
        _ = try await store.savePage(image, number: 1, bookID: legacy.id, in: scope)

        let loader = PageSource(image: image, holdPage: 1)
        let original = PocketDownloadModel(store: store)
        await original.updateAvailability(scope: scope, canTransfer: false, loadPage: loader.load)
        original.download(manga, chapter: chapter, loadPage: loader.load)
        try await waitUntil("The pending job should have a durable queue entry.") {
            await store.downloads(in: scope).contains { $0.id == chapter.id && $0.queuedAt != nil }
        }
        original.pause(chapter.id)
        try await waitUntil("A manual pause should remain stored.") {
            await store.downloads(in: scope).contains { $0.id == chapter.id && $0.queuedAt == nil }
        }
        await original.activate(nil)

        let reopened = PocketDownloadModel(store: store)
        await reopened.updateAvailability(scope: scope, canTransfer: true, loadPage: loader.load)
        precondition(reopened.items.contains { $0.id == chapter.id } && reopened.items.contains { $0.id == legacy.id })
        precondition(!reopened.isDownloading(chapter.id) && !reopened.isDownloading(legacy.id))
        await reopened.remove(chapter.id)
        let persisted = await store.downloads(in: scope).map(\.id)
        precondition(!persisted.contains(chapter.id) && persisted.contains(legacy.id) && loader.requests.isEmpty)
        await reopened.activate(nil)
    }

    private static func chapter(_ id: String) -> PocketChapter {
        PocketChapter(id: id, title: "Chapter", pageCount: 3, currentPage: nil, isRead: false)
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
    let holdPage: Int?
    private(set) var requests: [Int] = []

    init(image: Data, holdPage: Int? = nil) {
        self.image = image
        self.holdPage = holdPage
    }

    func load(_ chapter: PocketChapter, _ page: Int) async throws -> Data {
        requests.append(page)
        if page == holdPage { try await Task.sleep(for: .seconds(60)) }
        return image
    }
}
