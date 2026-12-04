import Foundation

@main
struct MediaReadingChecks {
    @MainActor
    static func main() async throws {
        let scope = PocketProgressScope(server: URL(string: "https://media-check.invalid")!, accountID: UUID().uuidString)
        let foreignScope = PocketProgressScope(server: scope.server, accountID: UUID().uuidString)
        let store = PocketMediaStore()
        do {
            try checkCatalogDelta()
            try await checkMedia(store, scope: scope, foreignScope: foreignScope)
            try await checkReadAhead(scope: scope)
            try await store.removeAccount(in: scope)
        } catch {
            try? await store.removeAccount(in: scope)
            throw error
        }
        print("Incremental catalog, disk cache, cover warmup, complete offline downloads, cached page reopens, and reader prefetch passed.")
    }

    private static func checkMedia(_ store: PocketMediaStore, scope: PocketProgressScope, foreignScope: PocketProgressScope) async throws {
        let image = try Data(contentsOf: URL(filePath: "KomangaPocket/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
        let manga = PocketManga(id: "check-series", title: "Media check", author: "", summary: "", libraryName: "Test", cover: .coverReference("check-series"), featured: nil)
        let chapter = PocketChapter(id: "check-chapter", title: "Chapter", pageCount: 2, currentPage: nil, isRead: false)

        let missingCover = await store.coverWarmupStatus(for: manga.id, in: scope)
        guard case .missing = missingCover else { preconditionFailure("Expected a missing cover before warmup.") }
        let initialSnapshot = PocketCachedCatalog(
            items: [manga], updated: .now, watermark: Date(timeIntervalSince1970: 5_000),
            lastFullRefresh: .now, libraries: ["library": "Test"]
        )
        try await store.saveCatalog(initialSnapshot, in: scope)
        try await store.cacheCover(image, for: manga.id, in: scope, allowsEviction: false)
        try await store.saveChapters([chapter], for: manga.id, in: scope)
        let reopened = PocketMediaStore()
        let warmedCover = await reopened.coverWarmupStatus(for: manga.id, in: scope)
        let foreignCover = await reopened.coverWarmupStatus(for: manga.id, in: foreignScope)
        guard case .cached = warmedCover, case .missing = foreignCover else {
            preconditionFailure("A warmed cover should remain cached for its own account only.")
        }
        let snapshot = await reopened.catalog(in: scope)
        let cover = await reopened.cover(for: manga.id, in: scope)
        let chapters = await reopened.chapters(for: manga.id, in: scope)
        let foreignCatalog = await reopened.catalog(in: foreignScope)
        precondition(snapshot?.items == [manga] && cover == image && chapters == [chapter] && foreignCatalog == nil)
        precondition(snapshot?.watermark == initialSnapshot.watermark && snapshot?.libraries == initialSnapshot.libraries)

        var versionedChapter = chapter
        versionedChapter.fileLastModified = "2026-01-01T01:00:00Z"
        try await store.cacheReaderPage(image, number: 1, chapter: versionedChapter, in: scope)
        let fromDisk = await reopened.cachedReaderPage(1, chapter: versionedChapter, in: scope)
        let unversionedHistory = await reopened.cachedReaderPage(1, chapter: chapter, in: scope)
        let foreignReaderPage = await reopened.cachedReaderPage(1, chapter: versionedChapter, in: foreignScope)
        precondition(fromDisk == image && unversionedHistory == image && foreignReaderPage == nil)

        var updatedChapter = versionedChapter
        updatedChapter.fileLastModified = "2026-01-02T01:00:00Z"
        let outdated = await reopened.cachedReaderPage(1, chapter: updatedChapter, in: scope)
        precondition(outdated == nil, "A changed source file must not reuse pages from the previous revision.")
        try await reopened.cacheReaderPage(Data([1, 2, 3]), number: 2, chapter: updatedChapter, in: scope)
        let invalidPage = await reopened.cachedReaderPage(2, chapter: updatedChapter, in: scope)
        let originalStillCached = await reopened.cachedReaderPage(1, chapter: versionedChapter, in: scope)
        precondition(invalidPage == nil && originalStillCached == image)
        try await reopened.cacheReaderPage(image, number: 2, chapter: updatedChapter, in: scope)
        let freshPage = await reopened.cachedReaderPage(2, chapter: updatedChapter, in: scope)
        let oldPageAfterReplacement = await reopened.cachedReaderPage(1, chapter: chapter, in: scope)
        let currentHistoryPage = await reopened.cachedReaderPage(2, chapter: chapter, in: scope)
        let lastRevisionPage = await reopened.cachedReaderPage(1, chapter: versionedChapter, in: scope)
        precondition(freshPage == image && oldPageAfterReplacement == nil
                     && currentHistoryPage == image && lastRevisionPage == image)

        _ = try await reopened.prepareDownload(manga, chapter: chapter, in: scope)
        let partial = try await reopened.savePage(image, number: 1, bookID: chapter.id, in: scope)
        let incompletePage = await reopened.downloadedPage(1, bookID: chapter.id, in: scope)
        precondition(!partial.isComplete && partial.pagesSaved == 1 && incompletePage == nil)

        let restarted = PocketMediaStore()
        let downloads = await restarted.downloads(in: scope)
        precondition(downloads.first?.pagesSaved == 1)
        let complete = try await restarted.savePage(image, number: 2, bookID: chapter.id, in: scope)
        try await restarted.clearCache(in: scope)
        let downloaded = await restarted.downloadedPage(1, bookID: chapter.id, in: scope)
        let clearedCatalog = await restarted.catalog(in: scope)
        let clearedReaderPage = await restarted.cachedReaderPage(2, chapter: updatedChapter, in: scope)
        let foreignPage = await restarted.downloadedPage(1, bookID: chapter.id, in: foreignScope)
        precondition(complete.isComplete && downloaded == image && clearedCatalog == nil
                     && clearedReaderPage == nil && foreignPage == nil)
    }

    private static func checkCatalogDelta() throws {
        func item(_ id: String, _ title: String) -> PocketManga {
            PocketManga(id: id, title: title, author: "", summary: "", libraryName: "Test", cover: nil, featured: nil)
        }
        let original = [item("alpha", "Alpha"), item("delete", "Delete"), item("retain", "Retain")]
        let watermark = Date(timeIntervalSince1970: 5_000)
        var delta = PocketCatalogDelta(watermark: watermark)
        let renamed = item("alpha", "Zulu")
        let added = item("added", "Added")
        let changed = watermark.addingTimeInterval(20)
        let next = delta.apply(PocketCatalogChangesPage(changes: [
            PocketCatalogChange(item: added, lastModified: changed, isDeleted: false),
            PocketCatalogChange(item: renamed, lastModified: watermark, isDeleted: false)
        ], nextPage: 1))
        precondition(next == 1, "Records in the boundary second must not cut off pagination.")
        let done = delta.apply(PocketCatalogChangesPage(changes: [
            PocketCatalogChange(item: original[1], lastModified: watermark, isDeleted: true),
            PocketCatalogChange(item: original[0], lastModified: watermark.addingTimeInterval(-1), isDeleted: false),
            PocketCatalogChange(item: item("retain", "Stale"), lastModified: watermark.addingTimeInterval(-60), isDeleted: false)
        ], nextPage: 2))
        precondition(done == nil && delta.watermark == changed)
        precondition(delta.merged(with: original) == [added, original[2], renamed])

        struct LegacyCatalog: Encodable {
            let items: [PocketManga]
            let updated: Date
        }
        let encoded = try JSONEncoder().encode(LegacyCatalog(items: original, updated: watermark))
        let legacy = try JSONDecoder().decode(PocketCachedCatalog.self, from: encoded)
        precondition(legacy.items == original && legacy.watermark == nil && legacy.lastFullRefresh == nil)
    }

    @MainActor
    private static func checkReadAhead(scope: PocketProgressScope) async throws {
        var starts: [Int: Int] = [:]
        var fetched: Set<Int> = []
        var active = 0
        var peak = 0
        let pipeline = PocketPagePipeline(scope: scope, pageCount: 24) { number in
            starts[number, default: 0] += 1
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            try await Task.sleep(for: .milliseconds(180))
            fetched.insert(number)
            return Data([UInt8(number)])
        }
        let firstPage = try await pipeline.page(1)
        precondition(firstPage == .bytes(Data([1])))
        pipeline.didPresent(1)
        try await waitUntil { fetched.contains(2) }
        let nextPage = try await pipeline.page(2)
        precondition(nextPage == .bytes(Data([2])) && starts[2] == 1, "Turning to a prefetched page must reuse its bytes.")
        pipeline.didPresent(2)
        try await waitUntil { Set(3...10).isSubset(of: fetched) }
        precondition(starts[3] == 1 && starts[11] == nil && peak == 2,
                     "Keep overlapping requests and prefetch only two of the eight upcoming pages at a time.")

        pipeline.setReadAhead(.off)
        pipeline.didPresent(3)
        try await Task.sleep(for: .milliseconds(230))
        precondition(starts[11] == nil, "Disabled prefetch must not fetch more pages.")

        pipeline.setReadAhead(.extended)
        try await waitUntil { Set(11...15).isSubset(of: fetched) }
        precondition(starts[15] == 1 && starts[16] == nil)
        pipeline.stop()
        do {
            _ = try await pipeline.page(24)
            preconditionFailure("A closed reader accepted another request.")
        } catch is CancellationError {}
    }

    @MainActor
    private static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        precondition(condition(), "Expected prefetch did not complete.")
    }
}
