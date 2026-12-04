import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct MediaReadingChecks {
    @MainActor
    static func main() async throws {
        let scope = PocketProgressScope(server: URL(string: "https://media-check.invalid")!, accountID: UUID().uuidString)
        let foreignScope = PocketProgressScope(server: scope.server, accountID: UUID().uuidString)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("komanga-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PocketMediaStore(storageRoot: root)
        try checkCatalogDelta()
        try await checkMedia(store, root: root, scope: scope, foreignScope: foreignScope)
        try await checkIncomingDownloadImages(root: root, scope: scope)
        try await checkCorruptDownload(root: root, scope: scope, pages: 2)
        try await checkCorruptDownload(root: root, scope: scope, pages: 3)
        try await checkReplacementDownload(root: root, scope: scope)
        try await checkUncommittedPage(root: root, scope: scope)
        try await checkManifestWriteFailure(root: root, scope: scope)
        try await checkLegacyDownload(root: root, scope: scope, complete: true)
        try await checkLegacyDownload(root: root, scope: scope, complete: false)
        try await checkReadAhead(scope: scope)
        try await checkDemandBeforePrefetch(scope: scope)
        try await checkJumpAndReversal(scope: scope)
        try await checkPrefetchRecovery(scope: scope)
        print("Incremental catalog, disk cache, cover warmup, complete offline downloads, cached page reopens, and reader prefetch passed.")
    }

    private static func checkMedia(
        _ store: PocketMediaStore, root: URL, scope: PocketProgressScope, foreignScope: PocketProgressScope
    ) async throws {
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
        let reopened = PocketMediaStore(storageRoot: root)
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
        versionedChapter.fileHash = String(repeating: "a", count: 64)
        try await store.cacheReaderPage(image, number: 1, chapter: versionedChapter, in: scope)
        let fromDisk = await reopened.cachedReaderPage(1, chapter: versionedChapter, in: scope)
        let unversionedHistory = await reopened.cachedReaderPage(1, chapter: chapter, in: scope)
        let foreignReaderPage = await reopened.cachedReaderPage(1, chapter: versionedChapter, in: foreignScope)
        precondition(fromDisk == image && unversionedHistory == image && foreignReaderPage == nil)

        var updatedChapter = versionedChapter
        updatedChapter.fileLastModified = "2026-01-02T01:00:00Z"
        updatedChapter.fileHash = String(repeating: "b", count: 64)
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

        let record = try await reopened.prepareDownload(manga, chapter: versionedChapter, in: scope)
        let generation = try generation(of: record)
        let partial = try await reopened.savePage(image, number: 1, bookID: chapter.id, generation: generation, in: scope)
        let incompletePage = await reopened.downloadedPage(1, bookID: chapter.id, in: scope)
        precondition(!partial.isComplete && partial.pagesSaved == 1 && incompletePage == image)

        let restarted = PocketMediaStore(storageRoot: root)
        let downloads = await restarted.downloads(in: scope)
        precondition(downloads.first?.pagesSaved == 1)
        let complete = try await restarted.savePage(image, number: 2, bookID: chapter.id, generation: generation, in: scope)
        try await restarted.clearCache(in: scope)
        let downloaded = await restarted.downloadedPage(1, bookID: chapter.id, in: scope)
        let clearedCatalog = await restarted.catalog(in: scope)
        let clearedReaderPage = await restarted.cachedReaderPage(2, chapter: updatedChapter, in: scope)
        let foreignPage = await restarted.downloadedPage(1, bookID: chapter.id, in: foreignScope)
        precondition(complete.isComplete && downloaded == image && clearedCatalog == nil
                     && clearedReaderPage == nil && foreignPage == nil)
    }

    private static let oldPage = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAH0lEQVR4AQEUAOv/ANYaNNYaNNYaNADWGjTWGjTWGjRIUAbZ5oNGzQAAAABJRU5ErkJggg==")!
    private static let newPage = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAH0lEQVR4AQEUAOv/AClG4SlG4SlG4QApRuEpRuEpRuFKhAfh3/hJowAAAABJRU5ErkJggg==")!
    private static let lastPage = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAH0lEQVR4AQEUAOv/AOuYEOuYEOuYEADrmBDrmBDrmBBjqglzHo4HrAAAAABJRU5ErkJggg==")!
    private static let fixtureManga = PocketManga(
        id: "download-series", title: "Download integrity fixture", author: "", summary: "", libraryName: "Test",
        cover: nil, featured: nil
    )

    private static func fixtureChapter(_ id: String, pages: Int = 2, version: Int = 1) -> PocketChapter {
        var chapter = PocketChapter(id: id, title: "Chapter", pageCount: pages, currentPage: nil, isRead: false,
                                    fileLastModified: "2026-01-0\(version)T00:00:00Z")
        chapter.fileSizeBytes = 320
        chapter.fileHash = String(repeating: String(version), count: 64)
        return chapter
    }

    private static func checkIncomingDownloadImages(root: URL, scope: PocketProgressScope) async throws {
        let jpeg = try jpegFixture()
        var jpegWithEmbeddedMarker = jpeg
        jpegWithEmbeddedMarker.insert(contentsOf: [0xff, 0xe2, 0x00, 0x04, 0xff, 0xd9], at: 2)
        let jpegWithTrailingData = jpegWithEmbeddedMarker + Data([0x10, 0x20])
        // PNG with valid chunk lengths, checksums, and IEND but an invalid zlib stream in IDAT.
        let brokenPixelsPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAH0lEQVQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEuCJHQAAAABJRU5ErkJggg==")!
        let invalidResponses: [(label: String, bytes: Data)] = [
            ("empty response", Data()),
            ("HTML error page", Data("<!doctype html><title>Upstream error</title>".utf8)),
            ("JPEG with truncated scan", Data(jpeg.dropLast(8))),
            ("JPEG without EOI", Data(jpeg.dropLast(2))),
            ("JPEG with EOI only inside an APP segment", Data(jpegWithEmbeddedMarker.dropLast(2))),
            ("PNG with truncated image data", Data(newPage.dropLast(25))),
            ("PNG without IEND", Data(newPage.dropLast(12))),
            ("nonempty unrecognized bytes", Data([0x31, 0x80, 0xfe, 0x00, 0x4f, 0x68])),
            ("PNG with undecodable image data", brokenPixelsPNG)
        ]
        var wronglyAccepted: [String] = []
        for (index, response) in invalidResponses.enumerated() {
            let store = PocketMediaStore(storageRoot: root)
            let chapter = fixtureChapter("invalid-incoming-image-\(index)")
            let prepared = try await store.prepareDownload(fixtureManga, chapter: chapter, in: scope)
            let token = try generation(of: prepared)
            let partial = try await store.savePage(oldPage, number: 1, bookID: chapter.id, generation: token, in: scope)
            do {
                _ = try await store.savePage(response.bytes, number: 2, bookID: chapter.id, generation: token, in: scope)
                wronglyAccepted.append(response.label)
                continue
            } catch PocketMediaError.invalidPage {
                // A rejected network response should leave no page file or receipt behind.
            }

            let reopened = PocketMediaStore(storageRoot: root)
            let current = await reopened.download(bookID: chapter.id, in: scope)
            let pageDirectory = bookDirectory(root: root, scope: scope, bookID: chapter.id)
                .appendingPathComponent("generations").appendingPathComponent(token.uuidString)
            try check(current?.pagesSaved == 1 && current?.bytes == Int64(oldPage.count) && current?.isComplete == false
                       && current?.pageReceipts == partial.pageReceipts && current?.nextMissingPage == 2,
                      "Rejected \(response.label) must leave progress and healthy receipts unchanged.")
            try check(!FileManager.default.fileExists(atPath: pageDirectory.appendingPathComponent("2.page").path),
                      "Rejected \(response.label) must never create a formal page file.")
            try check(await reopened.downloadedPage(1, bookID: chapter.id, in: scope) == oldPage,
                      "Rejected \(response.label) must leave the healthy page readable.")
            try check(await reopened.downloadedPage(2, bookID: chapter.id, in: scope) == nil,
                      "Rejected \(response.label) must not be available as a healthy page.")
            let replacement = index.isMultiple(of: 2) ? jpegWithTrailingData : newPage
            let complete = try await reopened.savePage(replacement, number: 2, bookID: chapter.id, generation: token, in: scope)
            try check(complete.isComplete && complete.pagesSaved == 2,
                      "A healthy retry must complete the same download after \(response.label).")
            try check(await reopened.downloadedPage(2, bookID: chapter.id, in: scope) == replacement,
                      "A healthy JPEG or PNG retry must be readable offline.")
            print("Incoming image PASS: rejected \(response.label), preserved page 1, completed on valid retry.")
        }
        try check(wronglyAccepted.isEmpty, "Storage accepted invalid incoming images: \(wronglyAccepted.joined(separator: ", ")).")
    }

    private static func jpegFixture() throws -> Data {
        let bytes = NSMutableData()
        guard let source = CGImageSourceCreateWithData(newPage as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CheckFailure("Could not set up a generated JPEG fixture.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        try check(CGImageDestinationFinalize(destination), "Could not encode a generated JPEG fixture.")
        let jpeg = bytes as Data
        try check(jpeg.suffix(2).elementsEqual([0xff, 0xd9]), "The fixture JPEG must end with EOI.")
        return jpeg
    }

    private static func checkCorruptDownload(root: URL, scope: PocketProgressScope, pages: Int) async throws {
        let chapter = fixtureChapter("corrupt-\(pages)", pages: pages)
        let store = PocketMediaStore(storageRoot: root)
        let prepared = try await store.prepareDownload(fixtureManga, chapter: chapter, in: scope, enqueue: true)
        let token = try generation(of: prepared)
        _ = try await store.savePage(oldPage, number: 1, bookID: chapter.id, generation: token, in: scope)
        var complete = try await store.savePage(newPage, number: 2, bookID: chapter.id, generation: token, in: scope)
        if pages > 2 {
            complete = try await store.savePage(lastPage, number: 3, bookID: chapter.id, generation: token, in: scope)
        }
        try check(complete.isComplete, "Seed an intact download before corrupting exactly one page.")
        let directory = bookDirectory(root: root, scope: scope, bookID: chapter.id)
            .appendingPathComponent("generations").appendingPathComponent(token.uuidString)
        let damagedFile = directory.appendingPathComponent("2.page")
        let damage = pages == 2 ? Data(repeating: 0x58, count: newPage.count) : oldPage
        try check(damage.count == newPage.count, "The damaged fixture must leave its file length unchanged.")
        try damage.write(to: damagedFile, options: .atomic)

        let reopened = PocketMediaStore(storageRoot: root)
        try check(await reopened.downloadedPage(2, bookID: chapter.id, in: scope) == nil,
                  "A same-size damaged bitmap must be rejected.")
        let damaged = await reopened.download(bookID: chapter.id, in: scope)
        try check(damaged?.isDamaged == true && damaged?.isComplete == false && damaged?.invalidPages == [2]
                   && damaged?.pagesSaved == pages - 1 && damaged?.nextMissingPage == 2,
                  "Only page 2 must be marked invalid. The valid receipts must remain counted.")
        try check(await reopened.downloadedPage(1, bookID: chapter.id, in: scope) == oldPage,
                  "Healthy pages before corruption must remain readable offline.")
        if pages > 2 {
            try check(await reopened.downloadedPage(3, bookID: chapter.id, in: scope) == lastPage,
                      "Healthy pages after the corrupt page must remain readable offline.")
        }

        let repair = try await reopened.prepareDownload(fixtureManga, chapter: chapter, in: scope, enqueue: true)
        try check(repair.generation == token && repair.nextMissingPage == 2,
                  "Repair should reuse healthy pages from the same generation.")
        let repaired = try await reopened.savePage(newPage, number: 2, bookID: chapter.id, generation: token, in: scope)
        let finalStore = PocketMediaStore(storageRoot: root)
        let persisted = await finalStore.download(bookID: chapter.id, in: scope)
        try check(repaired.isComplete && !repaired.isDamaged && repaired.nextMissingPage == nil
                   && persisted?.isComplete == true && persisted?.isDamaged == false,
                  "A successfully validated replacement must restore completeness across restart.")
        try check(await finalStore.downloadedPage(2, bookID: chapter.id, in: scope) == newPage,
                  "The repaired bytes must be readable offline.")
        try check(try Data(contentsOf: directory.appendingPathComponent("1.page")) == oldPage,
                  "Repair must not replace the healthy first page.")
        if pages > 2 {
            try check(try Data(contentsOf: directory.appendingPathComponent("3.page")) == lastPage,
                      "Repair must not replace the healthy page after the corrupt one.")
        }
        print("QA-01 PASS (\(pages) pages): same-size damage was isolated and repaired without rewriting healthy pages.")
    }

    private static func checkReplacementDownload(root: URL, scope: PocketProgressScope) async throws {
        for wasComplete in [true, false] {
            let old = fixtureChapter(wasComplete ? "complete-replacement" : "partial-replacement")
            var new = fixtureChapter(old.id, version: 2)
            new.fileLastModified = old.fileLastModified
            try check(old.pageCount == new.pageCount && old.fileSizeBytes == new.fileSizeBytes
                       && old.downloadRevision != new.downloadRevision,
                      "A changed content hash must distinguish versions even when other server metadata matches.")
            let store = PocketMediaStore(storageRoot: root)
            let first = try await store.prepareDownload(fixtureManga, chapter: old, in: scope, enqueue: true)
            let oldToken = try generation(of: first)
            _ = try await store.savePage(oldPage, number: 1, bookID: old.id, generation: oldToken, in: scope)
            if wasComplete {
                let complete = try await store.savePage(oldPage, number: 2, bookID: old.id, generation: oldToken, in: scope)
                try check(complete.isComplete, "The old generation must start complete in the QA-02A case.")
            }
            try check(await store.downloadedPage(1, bookID: old.id, in: scope,
                                                    expectedRevision: old.downloadRevision) == oldPage,
                      "The original store should be able to read the old active manifest before replacement.")
            let reopened = PocketMediaStore(storageRoot: root)
            try check(await reopened.downloadedPage(1, bookID: old.id, in: scope,
                                                      expectedRevision: new.downloadRevision, allowsLegacy: false) == nil,
                      "An explicitly requested new revision must not return old bytes.")
            let newRecord = try await reopened.prepareDownload(fixtureManga, chapter: new, in: scope, enqueue: true)
            let newToken = try generation(of: newRecord)
            try check(newToken != oldToken && newRecord.revision == new.downloadRevision
                       && newRecord.pagesSaved == 0 && newRecord.nextMissingPage == 1 && !newRecord.isComplete,
                      "A same-page-count new revision must start with a distinct empty generation.")
            try check(await store.downloadedPage(1, bookID: old.id, in: scope,
                                                    expectedRevision: old.downloadRevision) == nil,
                      "A manifest cached by another store instance must not survive atomic replacement.")
            do {
                _ = try await reopened.savePage(oldPage, number: 1, bookID: old.id, generation: oldToken, in: scope)
                throw CheckFailure("A stale asynchronous callback was allowed to write into the current generation.")
            } catch is PocketMediaError {}
            let oldDirectory = bookDirectory(root: root, scope: scope, bookID: old.id)
                .appendingPathComponent("generations").appendingPathComponent(oldToken.uuidString)
            try check(try Data(contentsOf: oldDirectory.appendingPathComponent("1.page")) == oldPage,
                      "Preparation must preserve the previously saved user bytes.")
            _ = try await reopened.savePage(newPage, number: 1, bookID: new.id, generation: newToken, in: scope)
            let complete = try await reopened.savePage(lastPage, number: 2, bookID: new.id, generation: newToken, in: scope)
            let finalStore = PocketMediaStore(storageRoot: root)
            let persisted = await finalStore.download(bookID: new.id, in: scope)
            try check(complete.isComplete && persisted?.generation == newToken
                       && persisted?.revision == new.downloadRevision && persisted?.pagesSaved == 2,
                      "The complete manifest must persist the exact new revision and both new receipts.")
            try check(await finalStore.downloadedPage(1, bookID: new.id, in: scope,
                                                       expectedRevision: new.downloadRevision) == newPage,
                      "Page 1 must be fetched again from the new revision.")
            try check(await finalStore.downloadedPage(2, bookID: new.id, in: scope,
                                                       expectedRevision: new.downloadRevision) == lastPage,
                      "The final page must match the new revision as well.")
            try check(await finalStore.downloadedPage(1, bookID: new.id, in: scope,
                                                       expectedRevision: old.downloadRevision) == nil,
                      "A superseded revision must not be mistaken for the active generation.")
        }
        print("QA-02A PASS: a completed download with the same page count is replaced without returning old bytes.")
        print("QA-02B PASS: a resumed download starts a separate generation and rejects stale page callbacks.")
    }

    private static func checkUncommittedPage(root: URL, scope: PocketProgressScope) async throws {
        let chapter = fixtureChapter("interrupted")
        let store = PocketMediaStore(storageRoot: root)
        let prepared = try await store.prepareDownload(fixtureManga, chapter: chapter, in: scope, enqueue: true)
        let token = try generation(of: prepared)
        let saved = try await store.savePage(oldPage, number: 1, bookID: chapter.id, generation: token, in: scope)
        let duplicate = try await store.savePage(oldPage, number: 1, bookID: chapter.id, generation: token, in: scope)
        try check(duplicate.pagesSaved == 1 && duplicate.bytes == saved.bytes && duplicate.nextMissingPage == 2,
                  "A duplicate committed response must not double count or advance the next page.")
        do {
            _ = try await store.savePage(newPage, number: 1, bookID: chapter.id, generation: token, in: scope)
            throw CheckFailure("A conflicting response was allowed to replace a committed page.")
        } catch PocketMediaError.incompleteDownload {}

        let directory = bookDirectory(root: root, scope: scope, bookID: chapter.id)
            .appendingPathComponent("generations").appendingPathComponent(token.uuidString)
        // Simulate a process exit after the file replacement and before the manifest receipt is committed.
        try oldPage.write(to: directory.appendingPathComponent("2.page"), options: .atomic)
        let reopened = PocketMediaStore(storageRoot: root)
        let recovered = await reopened.download(bookID: chapter.id, in: scope)
        try check(recovered?.isComplete == false && recovered?.pagesSaved == 1
                   && recovered?.nextMissingPage == 2 && recovered?.generation == token,
                  "A valid-looking file without its manifest receipt must not complete the download after restart.")
        try check(await reopened.downloadedPage(2, bookID: chapter.id, in: scope) == nil,
                  "Uncommitted bytes must not be returned as downloaded content.")
        try check(await reopened.downloadedPage(1, bookID: chapter.id, in: scope) == oldPage,
                  "The committed first page must survive an interrupted manifest update.")
        let complete = try await reopened.savePage(lastPage, number: 2, bookID: chapter.id, generation: token, in: scope)
        try check(complete.isComplete, "Resumption must safely replace the orphan file and commit the receipt.")
        let finalStore = PocketMediaStore(storageRoot: root)
        try check(await finalStore.downloadedPage(2, bookID: chapter.id, in: scope) == lastPage,
                  "Restart must read the newly committed page rather than the orphan bytes.")
        print("Interrupted manifest commit and duplicate writes passed with an isolated store restart.")
    }

    private static func checkManifestWriteFailure(root: URL, scope: PocketProgressScope) async throws {
        let chapter = fixtureChapter("manifest-write-failure")
        let store = PocketMediaStore(storageRoot: root)
        let prepared = try await store.prepareDownload(fixtureManga, chapter: chapter, in: scope, enqueue: true)
        let token = try generation(of: prepared)
        _ = try await store.savePage(oldPage, number: 1, bookID: chapter.id, generation: token, in: scope)
        let directory = bookDirectory(root: root, scope: scope, bookID: chapter.id)
        let files = FileManager.default
        let permissions = try files.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        guard let permissions else { throw CheckFailure("Could not inspect fixture-directory permissions.") }
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? files.setAttributes([.posixPermissions: permissions], ofItemAtPath: directory.path) }
        // Keep the generation directory writable so the page lands. Deny its manifest replacement only.
        guard !files.isWritableFile(atPath: directory.path) else {
            print("Manifest permission-fault injection skipped under elevated privileges. Crash-window case passed separately.")
            return
        }
        do {
            _ = try await store.savePage(lastPage, number: 2, bookID: chapter.id, generation: token, in: scope)
            throw CheckFailure("The test fixture allowed a manifest update in a read-only directory.")
        } catch is CocoaError {}
        let writtenPage = directory.appendingPathComponent("generations").appendingPathComponent(token.uuidString)
            .appendingPathComponent("2.page")
        try check(try Data(contentsOf: writtenPage) == lastPage,
                  "The test must fail after writing the page, at the manifest commit.")

        try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: directory.path)
        let reopened = PocketMediaStore(storageRoot: root)
        let record = await reopened.download(bookID: chapter.id, in: scope)
        try check(record?.pagesSaved == 1 && record?.isComplete == false && record?.nextMissingPage == 2,
                  "A failed atomic manifest replacement must leave the previous committed state readable.")
        try check(await reopened.downloadedPage(2, bookID: chapter.id, in: scope) == nil,
                  "The page file must remain uncommitted after a real manifest-write error.")
        let retried = try await reopened.savePage(lastPage, number: 2, bookID: chapter.id, generation: token, in: scope)
        try check(retried.isComplete, "The same page should commit after fixture storage becomes writable again.")
        print("Manifest permission-fault injection passed: failed commit did not publish completion and the page could be retried.")
    }

    private struct LegacyRecord: Encodable {
        let manga: PocketManga
        let chapter: PocketChapter
        let pagesSaved: Int
        let bytes: Int64
        let isComplete: Bool
        let updated: Date
        let queuedAt: Date?
    }

    private static func checkLegacyDownload(root: URL, scope: PocketProgressScope, complete: Bool) async throws {
        let chapter = fixtureChapter(complete ? "legacy-flat-complete" : "legacy-flat-partial")
        let directory = bookDirectory(root: root, scope: scope, bookID: chapter.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pages = complete ? 2 : 1
        var legacyChapter = chapter
        legacyChapter.fileHash = nil
        legacyChapter.fileSizeBytes = nil
        let original = LegacyRecord(manga: fixtureManga, chapter: legacyChapter, pagesSaved: pages,
                                    bytes: Int64(oldPage.count * pages), isComplete: complete,
                                    updated: .now, queuedAt: complete ? nil : .now)
        try JSONEncoder().encode(original).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        try oldPage.write(to: directory.appendingPathComponent("1.page"), options: .atomic)
        if complete {
            try oldPage.write(to: directory.appendingPathComponent("2.page"), options: .atomic)
        }
        let store = PocketMediaStore(storageRoot: root)
        let legacy = await store.download(bookID: chapter.id, in: scope)
        try check(legacy?.isLegacy == true && legacy?.generation == nil && legacy?.pagesSaved == pages,
                  "The old flat manifest must decode without giving its unchecked pages a new version identity.")
        try check(await store.downloadedPage(1, bookID: chapter.id, in: scope) == oldPage,
                  "A healthy committed old download page should still work offline.")
        if complete {
            try check(await store.downloadedPage(2, bookID: chapter.id, in: scope) == oldPage,
                      "An existing complete legacy chapter must remain readable without re-downloading.")
        }
        try check(await store.downloadedPage(1, bookID: chapter.id, in: scope,
                                              expectedRevision: chapter.downloadRevision, allowsLegacy: false) == nil,
                  "Connected reads must not silently treat legacy bytes as belonging to the current server revision.")
        let fresh = try await store.prepareDownload(fixtureManga, chapter: chapter, in: scope, enqueue: true)
        try check(!fresh.isLegacy && fresh.generation != nil && fresh.pagesSaved == 0 && fresh.nextMissingPage == 1,
                  "An explicit re-download must start with an empty verified generation.")
        try check(try Data(contentsOf: directory.appendingPathComponent("1.page")) == oldPage,
                  "Legacy bytes must not be deleted as a condition of upgrading.")
        var unknown = chapter
        unknown.fileHash = nil
        unknown.fileLastModified = nil
        do {
            _ = try await store.prepareDownload(fixtureManga, chapter: unknown, in: scope, enqueue: true)
        } catch PocketMediaError.revisionUnavailable {
            let unmodified = await store.download(bookID: chapter.id, in: scope)
            try check(unmodified?.generation == fresh.generation && unmodified?.revision == fresh.revision,
                      "Unavailable server revision evidence must not restamp an active download.")
            print("Legacy flat manifest compatibility and unknown-version rejection passed.")
            return
        }
        throw CheckFailure("An unversioned request was accepted in place of an existing verified generation.")
    }

    private static func generation(of item: PocketOfflineDownload) throws -> UUID {
        guard let generation = item.generation else { throw CheckFailure("Expected a verified download generation.") }
        return generation
    }

    private static func bookDirectory(root: URL, scope: PocketProgressScope, bookID: String) -> URL {
        func hash(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return root.appendingPathComponent("KomangaPocketDownloads.v1")
            .appendingPathComponent("\(hash(scope.server.absoluteString))-\(hash(scope.accountID))")
            .appendingPathComponent(hash(bookID))
    }

    private struct CheckFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw CheckFailure(message) }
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
    private final class Gate {
        var isOpen = false
    }

    @MainActor
    private static func checkDemandBeforePrefetch(scope: PocketProgressScope) async throws {
        let requests = PocketImageRequests(maximumActiveRequests: 1, countLimit: 5, totalCostLimit: 50)
        var started: [String] = []
        var queued: Set<String> = []
        let firstRequest = Gate()
        func request(_ key: String, isPrefetch: Bool = false) async throws -> Data {
            queued.insert(key)
            return try await requests.data(for: key, scope: scope, isPrefetch: isPrefetch) {
                started.append(key)
                while key == "current", !firstRequest.isOpen {
                    try await Task.sleep(for: .milliseconds(5))
                }
                return Data(key.utf8)
            }
        }
        let current = Task { try await request("current") }
        try await waitUntil { started == ["current"] }
        let speculative = Task { try await request("speculative", isPrefetch: true) }
        try await waitUntil { queued.contains("speculative") }
        let visible = Task { try await request("visible") }
        try await waitUntil { queued.contains("visible") }
        firstRequest.isOpen = true
        _ = try await (current.value, speculative.value, visible.value)
        precondition(started == ["current", "visible", "speculative"], "Visible reads should pass queued prefetches.")
        print("Paging priority PASS: foreground request started before an older speculative request.")
    }

    @MainActor
    private static func checkJumpAndReversal(scope: PocketProgressScope) async throws {
        var starts: [Int: Int] = [:]
        let targetRequest = Gate()
        let pipeline = PocketPagePipeline(scope: scope, pageCount: 24) { number in
            starts[number, default: 0] += 1
            while number == 7, !targetRequest.isOpen { try await Task.sleep(for: .milliseconds(5)) }
            return Data([UInt8(number)])
        }
        defer { pipeline.stop() }
        pipeline.didPresent(1)
        try await waitUntil { starts[7] == 1 }
        let target = Task { try await pipeline.page(7) }
        try await Task.sleep(for: .milliseconds(20))
        targetRequest.isOpen = true
        let page = try await target.value
        precondition(page == .bytes(Data([7])) && starts[7] == 1, "Jump must reuse an in-flight target.")

        let reversed = try await pipeline.page(6)
        precondition(reversed == .bytes(Data([6])) && starts[6] == 1, "Reverse read should reuse the previous window.")
        pipeline.didPresent(7)
        pipeline.didPresent(6)
        try await waitUntil { starts[1] == 1 }
        precondition(starts[5] == 1 && starts[7] == 1)
        print("Paging window PASS: jump reused the in-flight target and reversal reused adjacent bytes.")
    }

    @MainActor
    private static func checkPrefetchRecovery(scope: PocketProgressScope) async throws {
        var starts: [Int: Int] = [:]
        let recovery = Gate()
        let pipeline = PocketPagePipeline(scope: scope, pageCount: 208, readAhead: .light) { number in
            starts[number, default: 0] += 1
            if number == 73, !recovery.isOpen { throw KomgaConnectionError.timeout }
            return Data([UInt8(number)])
        }
        defer { pipeline.stop() }
        pipeline.didPresent(72)
        try await waitUntil { starts[73] == 1 && starts[76] == 1 }
        pipeline.didPresent(74)
        try await waitUntil { starts[78] == 1 }
        pipeline.didPresent(72)
        try await waitUntil { starts[68] == 1 }
        precondition(starts[73] == 1, "Viewport changes must not repeatedly prefetch a failed page.")

        recovery.isOpen = true
        let retried = try await pipeline.page(73)
        let revisited = try await pipeline.page(73)
        precondition(retried == .bytes(Data([73])) && revisited == retried && starts[73] == 2)
        print("Paging timeout PASS: later pages progressed, page 73 retried once and backscroll reused its bytes.")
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
