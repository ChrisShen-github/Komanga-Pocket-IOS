import Foundation

@main
struct StorageRevisionChecks {
    private static let modified = "2026-01-01T00:00:00Z"
    private static let oldHash = "b7f347c1ecb05940a1e5b93c00371da5"
    private static let newHash = "d943417a0c11f0184d70d53bedbb10ee"
    private static let oldPage = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAH0lEQVR4AQEUAOv/ANYaNNYaNNYaNADWGjTWGjTWGjRIUAbZ5oNGzQAAAABJRU5ErkJggg==")!
    private static let newPage = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAH0lEQVR4AQEUAOv/AClG4SlG4SlG4QApRuEpRuEpRuFKhAfh3/hJowAAAABJRU5ErkJggg==")!

    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("storage-revision-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = PocketProgressScope(server: URL(string: "https://revision-check.invalid")!, accountID: UUID().uuidString)
        let store = PocketMediaStore(storageRoot: root)
        let manga = PocketManga(id: "series", title: "Fixture", author: "", summary: "", libraryName: "Test",
                                cover: nil, featured: nil)
        let old = try chapter(metadata: ["fileHash": oldHash, "fileLastModified": modified, "sizeBytes": oldPage.count * 2])
        let replacement = try chapter(metadata: ["fileHash": newHash, "fileLastModified": modified, "sizeBytes": newPage.count * 2])
        let unknown = try chapter(metadata: ["fileHash": NSNull(), "fileLastModified": NSNull(), "sizeBytes": NSNull()])
        try checkDecoding(old: old, replacement: replacement, unknown: unknown)

        let original = try await download(old, page: oldPage, manga: manga, store: store, scope: scope)
        let model = PocketDownloadModel(store: store)
        await model.updateAvailability(scope: scope, canTransfer: true, loadChapter: { _ in unknown },
                                       loadPage: { _, _ in throw CheckFailure("Unexpected queue transfer") })
        try check(model.status(for: original) == .downloaded, "Seed download should be complete")
        await model.reconcileDownloads(loadChapter: { _ in unknown })
        try check(model.status(for: original) == .legacy, "Fresh missing revision must show as unverified")
        try check(model.hasUnverifiedServerRevision(old.id), "Missing revision must be tracked for the active download")

        let current = await model.chapterForReading(original, loadChapter: { _ in unknown })
        try check(current?.downloadRevision == nil && current != nil, "Online reader must receive fresh chapter metadata")
        let onlinePage = await store.downloadedPage(1, bookID: old.id, in: scope, expectedRevision: current?.downloadRevision,
                                                    allowsLegacy: false, expectedPageCount: old.pageCount)
        try check(onlinePage == nil, "Fresh metadata without a version cannot select an old page online")
        await model.updateAvailability(scope: scope, canTransfer: false, loadChapter: { _ in unknown },
                                       loadPage: { _, _ in throw CheckFailure("Unexpected transfer offline") })
        let offline = await model.chapterForReading(original, loadChapter: { _ in unknown })
        try check(offline?.downloadRevision == old.downloadRevision, "Offline entry must keep the saved version")
        let savedPage = await store.downloadedPage(1, bookID: old.id, in: scope, expectedRevision: offline?.downloadRevision)
        try check(savedPage == oldPage, "Marking the current version unknown must preserve the offline copy")

        await model.noteChapters([old], in: scope)
        try check(model.status(for: original) == .downloaded, "A later matching revision must restore verified status")

        await model.updateAvailability(scope: scope, canTransfer: true, loadChapter: { _ in old },
                                       loadPage: { _, _ in throw CheckFailure("A complete generation should not fetch pages") })
        await model.reconcileDownloads(loadChapter: { _ in unknown })
        try check(model.status(for: original) == .legacy, "The manual recheck must start with an unverified version")
        model.download(manga, chapter: old, loadChapter: { _ in old },
                       loadPage: { _, _ in throw CheckFailure("A manual recheck must reuse the existing complete generation") })
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while model.status(for: original) == .legacy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let checkedAgain = await store.download(bookID: old.id, in: scope)
        try check(model.status(for: original) == .downloaded && model.actionError == nil &&
                  checkedAgain?.generation == original.generation,
                  "A successful manual recheck must clear the status without downloading the chapter again")

        await model.noteChapters([replacement], in: scope)
        let updated = await store.download(bookID: old.id, in: scope)
        try check(updated?.isObsolete == true, "Changed hash alone must mark the prior version obsolete")
        let mismatched = await store.downloadedPage(1, bookID: old.id, in: scope, expectedRevision: replacement.downloadRevision,
                                                     allowsLegacy: false, expectedPageCount: replacement.pageCount)
        try check(mismatched == nil, "An obsolete generation must not return a page for the replacement")
        let new = try await download(replacement, page: newPage, manga: manga, store: store, scope: scope)
        try check(new.generation != original.generation && new.revision == replacement.downloadRevision,
                  "New content must commit an independent generation")
        for number in 1...replacement.pageCount {
            let bytes = await store.downloadedPage(number, bookID: old.id, in: scope, expectedRevision: replacement.downloadRevision)
            try check(bytes == newPage && bytes != oldPage, "The replacement must contain only its own bytes")
        }
        do {
            _ = try await store.prepareDownload(manga, chapter: unknown, in: scope)
            throw CheckFailure("A missing revision must not prepare a download")
        } catch PocketMediaError.revisionUnavailable {
            let stillNew = await store.download(bookID: old.id, in: scope)
            try check(stillNew?.generation == new.generation && stillNew?.isComplete == true,
                      "Failed preparation must preserve the committed generation")
        }
        print("Storage revision PASS: JSON fields, missing revision status, offline snapshot, same-size/same-time changed hash and new page bytes.")
    }

    private static func checkDecoding(old: PocketChapter, replacement: PocketChapter, unknown: PocketChapter) throws {
        try check(old.pageCount == replacement.pageCount && old.fileLastModified == replacement.fileLastModified,
                  "Fixture must change neither timestamp nor page count")
        try check(oldPage.count == newPage.count && oldPage != newPage && old.fileSizeBytes == replacement.fileSizeBytes,
                  "Fixture must retain the file size while changing the page bytes")
        try check(old.fileHash == oldHash && replacement.fileHash == newHash && old.fileLastModified == modified &&
                  old.fileSizeBytes == Int64(oldPage.count * 2) && old.downloadRevision != replacement.downloadRevision,
                  "The Komga JSON fields must feed the download revision")
        let hashlessOld = try chapter(metadata: ["fileHash": "", "fileLastModified": modified, "sizeBytes": oldPage.count * 2])
        let hashlessReplacement = try chapter(metadata: ["fileHash": "", "fileLastModified": modified,
                                                         "sizeBytes": newPage.count * 2])
        try check(hashlessOld.downloadRevision == hashlessReplacement.downloadRevision,
                  "Identical hashless server metadata cannot distinguish the changed bytes")
        let missing = try chapter(metadata: [:])
        let sizeOnly = try chapter(metadata: ["sizeBytes": 5_000_000_001])
        let timestampOnly = try chapter(metadata: ["fileLastModified": modified])
        let fallback = try chapter(metadata: ["fileHash": "", "fileLastModified": modified, "sizeBytes": 5_000_000_001])
        let whitespaceOnly = try chapter(metadata: ["fileHash": " \t", "fileLastModified": " \n"])
        let revisedSize = try chapter(metadata: ["fileHash": "", "fileLastModified": modified, "sizeBytes": 5_000_000_002])
        let revisedTime = try chapter(metadata: ["fileHash": "", "fileLastModified": "2026-01-01T00:00:01Z",
                                                 "sizeBytes": 5_000_000_001])
        let hashOnly = try chapter(metadata: ["fileHash": oldHash])
        try check(unknown.downloadRevision == nil && missing.downloadRevision == nil && whitespaceOnly.downloadRevision == nil,
                  "Missing, null and whitespace-only fields must leave the version unknown")
        try check(sizeOnly.fileSizeBytes == 5_000_000_001 && sizeOnly.downloadRevision == nil,
                  "sizeBytes must decode as Int64 and cannot establish the revision alone")
        try check(hashOnly.downloadRevision?.fileHash == oldHash && timestampOnly.downloadRevision?.fileLastModified == modified,
                  "A hash alone or timestamp without size must supply the appropriate revision")
        try check(fallback.downloadRevision?.fileHash == nil && fallback.downloadRevision?.fileSizeBytes == 5_000_000_001 &&
                  fallback.downloadRevision != revisedSize.downloadRevision && fallback.downloadRevision != revisedTime.downloadRevision,
                  "The hashless fallback must distinguish a size or timestamp change")
    }

    private static func chapter(metadata: [String: Any]) throws -> PocketChapter {
        var payload: [String: Any] = [
            "id": "book", "name": "Chapter", "seriesId": "series", "seriesTitle": "Fixture",
            "libraryId": "library", "deleted": false, "metadata": ["title": "Chapter"],
            "media": ["pagesCount": 2, "mediaType": "application/zip"]
        ]
        payload.merge(metadata) { _, updated in updated }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(KomgaBookRecord.self, from: data).chapter
    }

    private static func download(_ chapter: PocketChapter, page: Data, manga: PocketManga, store: PocketMediaStore,
                                 scope: PocketProgressScope) async throws -> PocketOfflineDownload {
        var entry = try await store.prepareDownload(manga, chapter: chapter, in: scope)
        guard let generation = entry.generation else { throw CheckFailure("Missing download generation") }
        for number in 1...chapter.pageCount {
            entry = try await store.savePage(page, number: number, bookID: chapter.id, generation: generation, in: scope)
        }
        try check(entry.isComplete, "Fixture chapter must be complete")
        return entry
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw CheckFailure(message) }
    }

    private struct CheckFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
