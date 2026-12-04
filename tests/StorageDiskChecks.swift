import CryptoKit
import Foundation

@main
@MainActor
struct StorageDiskChecks {
    private static let files = FileManager.default
    private static let smallPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAH0lEQVR4AQEUAOv/ANYaNNYaNNYaNADWGjTWGjTWGjRIUAbZ5oNGzQAAAABJRU5ErkJggg==")!
    private static let manga = PocketManga(id: "disk-fixture", title: "Disk fixture", author: "", summary: "",
                                         libraryName: "Test", cover: nil, featured: nil)
    private static let server = URL(string: "https://disk-storage-check.invalid")!

    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.count == 2, arguments[0] == "--capacity-volume" {
            let volume = URL(fileURLWithPath: arguments[1], isDirectory: true)
            try await checkDiskFull(on: volume)
            return
        }
        precondition(arguments.isEmpty)
        let root = try makeRoot(under: files.temporaryDirectory)
        defer { try? files.removeItem(at: root) }
        try await checkRetentionAndDeletion(in: root)
    }

    private static func checkRetentionAndDeletion(in root: URL) async throws {
        let scope = PocketProgressScope(server: server, accountID: "first-test-account")
        let otherScope = PocketProgressScope(server: server, accountID: "other-test-account")
        let store = PocketMediaStore(storageRoot: root)
        let old = chapter(hash: "a")
        let current = chapter(hash: "b")
        let oldGeneration = try requireGeneration(await store.prepareDownload(manga, chapter: old, in: scope))
        for number in 1...2 {
            _ = try await store.savePage(smallPNG, number: number, bookID: old.id, generation: oldGeneration, in: scope)
        }
        let currentGeneration = try requireGeneration(await store.prepareDownload(manga, chapter: current, in: scope))
        _ = try await store.savePage(smallPNG, number: 1, bookID: current.id, generation: currentGeneration, in: scope)
        let chapterURL = directory(in: root, chapter: current, scope: scope)
        let activeURL = chapterURL.appending(path: "generations/\(currentGeneration.uuidString)")
        let oldURL = chapterURL.appending(path: "generations/\(oldGeneration.uuidString)")
        let orphanURL = activeURL.appending(path: "2.page")
        // Simulate termination after the page write and before the manifest commit.
        try smallPNG.write(to: orphanURL, options: .atomic)
        let foreignGeneration = try requireGeneration(await store.prepareDownload(manga, chapter: old, in: otherScope))
        _ = try await store.savePage(smallPNG, number: 1, bookID: old.id, generation: foreignGeneration, in: otherScope)

        try await store.cacheCover(smallPNG, for: manga.id, in: scope, allowsEviction: false)
        let cacheBefore = await store.cacheSize(in: scope)
        let reopened = PocketMediaStore(storageRoot: root)
        let summary = await reopened.downloads(in: scope)
        let orphan = await reopened.downloadedPage(2, bookID: current.id, in: scope)
        let payloads = try files.contentsOfDirectory(at: activeURL, includingPropertiesForKeys: nil)
            + files.contentsOfDirectory(at: oldURL, includingPropertiesForKeys: nil)
        let physicalPageBytes = try payloads.filter { $0.pathExtension == "page" }.reduce(0) { bytes, url in
            bytes + (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        precondition(summary.count == 1 && summary[0].bytes == smallPNG.count && summary[0].pagesSaved == 1)
        precondition(physicalPageBytes == 4 * smallPNG.count && orphan == nil && !summary[0].isComplete)

        try await reopened.clearCache(in: scope)
        let cacheAfter = await reopened.cacheSize(in: scope)
        let page = await reopened.downloadedPage(1, bookID: current.id, in: scope)
        precondition(cacheBefore > 0 && cacheAfter == 0 && page == smallPNG)
        precondition(files.fileExists(atPath: orphanURL.path) && files.fileExists(atPath: oldURL.path))
        try await reopened.removeDownload(current.id, in: scope)
        let foreignPage = await reopened.downloadedPage(1, bookID: current.id, in: otherScope)
        precondition(!files.fileExists(atPath: chapterURL.path) && foreignPage == smallPNG)
        print("Disk generations PASS: active manifest \(smallPNG.count) B, four page files \(physicalPageBytes) B. Orphan unreadable, cache clear preserves downloads, explicit deletion removes all local generations.")
    }

    private static func checkDiskFull(on volume: URL) async throws {
        let values = try volume.resourceValues(forKeys: [.isVolumeKey, .volumeTotalCapacityKey])
        precondition(values.isVolume == true && (1...64 * 1_024 * 1_024).contains(values.volumeTotalCapacity ?? 0),
                     "Only a dedicated mounted test volume of at most 64 MiB may be filled.")
        let root = try makeRoot(under: volume)
        defer { try? files.removeItem(at: root) }
        let scope = PocketProgressScope(server: server, accountID: "capacity-test-account")
        let store = PocketMediaStore(storageRoot: root)
        let chapter = chapter(hash: "a")
        let generation = try requireGeneration(await store.prepareDownload(manga, chapter: chapter, in: scope))
        _ = try await store.savePage(smallPNG, number: 1, bookID: chapter.id, generation: generation, in: scope)
        let largePage = try Data(contentsOf: URL(filePath: "KomangaPocket/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
        let filler = root.appending(path: "space-fixture")
        try fillToCapacity(at: filler)
        do {
            _ = try await store.savePage(largePage, number: 2, bookID: chapter.id, generation: generation, in: scope)
            preconditionFailure("Expected the full fixture volume to reject the second page.")
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            let reopened = PocketMediaStore(storageRoot: root)
            let manifest = await reopened.download(bookID: chapter.id, in: scope)
            let first = await reopened.downloadedPage(1, bookID: chapter.id, in: scope)
            let second = await reopened.downloadedPage(2, bookID: chapter.id, in: scope)
            precondition(manifest?.pagesSaved == 1 && manifest?.isComplete == false && first == smallPNG && second == nil)
            try files.removeItem(at: filler)
            let complete = try await reopened.savePage(largePage, number: 2, bookID: chapter.id, generation: generation, in: scope)
            precondition(complete.isComplete && complete.pagesSaved == 2)
            print("Disk capacity PASS: actual fileWriteOutOfSpace (\(error.errorCode)), one healthy page survives, retry completes after free space returns.")
        }
    }

    private static func fillToCapacity(at url: URL) throws {
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        let block = Data(repeating: 0xA5, count: 64 * 1_024)
        do {
            for _ in 0..<(1_024 + 1) { try file.write(contentsOf: block) }
            preconditionFailure("The bounded fill must reach the test volume capacity.")
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            return
        }
    }

    private static func chapter(hash: String) -> PocketChapter {
        var chapter = PocketChapter(id: "disk-chapter", title: "Disk chapter", pageCount: 2, currentPage: nil, isRead: false)
        chapter.fileHash = String(repeating: hash, count: 64)
        return chapter
    }

    private static func requireGeneration(_ record: PocketOfflineDownload) throws -> UUID {
        guard let generation = record.generation else { throw PocketMediaError.incompleteDownload }
        return generation
    }

    private static func makeRoot(under container: URL) throws -> URL {
        let root = container.appending(path: "komanga-disk-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private static func directory(in root: URL, chapter: PocketChapter, scope: PocketProgressScope) -> URL {
        func key(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return root.appending(path: "KomangaPocketDownloads.v1/\(key(scope.server.absoluteString))-\(key(scope.accountID))/\(key(chapter.id))")
    }
}
