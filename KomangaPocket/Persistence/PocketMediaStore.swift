import CryptoKit
import Foundation
import ImageIO

struct PocketCachedCatalog: Codable, Sendable {
    let items: [PocketManga]
    let updated: Date
    var watermark: Date? = nil
    var lastFullRefresh: Date? = nil
    var libraries: [String: String]? = nil
}

struct PocketOfflineDownload: Codable, Identifiable, Sendable {
    let manga: PocketManga
    let chapter: PocketChapter
    var pagesSaved: Int
    var bytes: Int64
    var isComplete: Bool
    var updated: Date
    var queuedAt: Date? = nil

    var id: String { chapter.id }
}

actor PocketMediaStore {
    static let shared = PocketMediaStore()

    enum CoverWarmupStatus {
        case cached
        case missing
        case full
    }

    private struct CacheEntry {
        let url: URL
        let bytes: Int64
        var lastUsed: Date
    }

    private struct PageInventory {
        let contiguousPages: Int
        let bytes: Int64
    }

    private let files = FileManager.default
    private let maximumCoverBytes: Int64 = 96 * 1_024 * 1_024
    private let maximumCoverFiles = 800
    private let maximumSingleCoverBytes = 4 * 1_024 * 1_024
    private let maximumCatalogBytes = 32 * 1_024 * 1_024
    private let maximumReaderPageBytes: Int64 = 384 * 1_024 * 1_024
    private let maximumReaderPageFiles = 1_200
    private let maximumSingleReaderPageBytes = 24 * 1_024 * 1_024
    private var coverEntries: [URL: CacheEntry]?
    private var readerPageEntries: [URL: CacheEntry]?

    func catalog(in scope: PocketProgressScope) -> PocketCachedCatalog? {
        guard let directory = cacheDirectory(in: scope) else { return nil }
        return read(PocketCachedCatalog.self, at: directory.appending(path: "catalog.json"))
    }

    func saveCatalog(_ snapshot: PocketCachedCatalog, in scope: PocketProgressScope) throws {
        try Task.checkCancellation()
        guard let directory = cacheDirectory(in: scope) else { throw PocketMediaError.storageUnavailable }
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= maximumCatalogBytes else { return }
        try write(data, at: directory.appending(path: "catalog.json"))
    }

    func chapters(for mangaID: String, in scope: PocketProgressScope) -> [PocketChapter]? {
        guard let directory = cacheDirectory(in: scope) else { return nil }
        return read([PocketChapter].self, at: chapterIndexURL(for: mangaID, in: directory))
    }

    func saveChapters(_ chapters: [PocketChapter], for mangaID: String, in scope: PocketProgressScope) throws {
        guard let directory = cacheDirectory(in: scope) else { throw PocketMediaError.storageUnavailable }
        try write(JSONEncoder().encode(chapters), at: chapterIndexURL(for: mangaID, in: directory))
    }

    func cover(for seriesID: String, in scope: PocketProgressScope, freshWithin maximumAge: TimeInterval? = nil) -> Data? {
        guard let url = coverURL(for: seriesID, in: scope), let data = try? Data(contentsOf: url) else { return nil }
        guard Self.isCompleteImage(data) else {
            try? removeIfPresent(url)
            coverEntries?.removeValue(forKey: url)
            return nil
        }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        if let maximumAge, let written = values?.creationDate,
           Date.now.timeIntervalSince(written) > maximumAge { return nil }
        if let used = values?.contentModificationDate, Date.now.timeIntervalSince(used) > 600 {
            try? files.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
            coverEntries?[url]?.lastUsed = .now
        }
        return data
    }

    func coverWarmupStatus(for seriesID: String, in scope: PocketProgressScope) -> CoverWarmupStatus {
        guard let url = coverURL(for: seriesID, in: scope) else { return .full }
        if files.fileExists(atPath: url.path) { return .cached }
        var entries = coverEntries ?? indexCacheFiles(extension: "cover")
        entries.removeValue(forKey: url)
        coverEntries = entries
        let bytes = entries.values.reduce(Int64(0)) { $0 + $1.bytes }
        // Leave room for one complete image before starting its transfer.
        guard entries.count < maximumCoverFiles,
              bytes <= maximumCoverBytes - Int64(maximumSingleCoverBytes) else { return .full }
        return .missing
    }

    func cacheCover(_ bytes: Data, for seriesID: String, in scope: PocketProgressScope, allowsEviction: Bool = true) throws {
        try Task.checkCancellation()
        guard let url = coverURL(for: seriesID, in: scope) else { throw PocketMediaError.storageUnavailable }
        guard bytes.count <= maximumSingleCoverBytes, Self.isCompleteImage(bytes) else { return }
        var entries = coverEntries ?? indexCacheFiles(extension: "cover")
        if !allowsEviction {
            let otherBytes = entries.values.reduce(Int64(0)) { $0 + $1.bytes } - (entries[url]?.bytes ?? 0)
            guard entries.count < maximumCoverFiles || entries[url] != nil,
                  otherBytes + Int64(bytes.count) <= maximumCoverBytes else { return }
        }
        try write(bytes, at: url)
        try? files.setAttributes([.creationDate: Date.now], ofItemAtPath: url.path)
        entries[url] = CacheEntry(url: url, bytes: Int64(bytes.count), lastUsed: .now)
        var total = entries.values.reduce(Int64(0)) { $0 + $1.bytes }
        if total > maximumCoverBytes || entries.count > maximumCoverFiles {
            for entry in entries.values.sorted(by: { $0.lastUsed < $1.lastUsed }) {
                guard total > maximumCoverBytes || entries.count > maximumCoverFiles else { break }
                do {
                    try removeIfPresent(entry.url)
                    entries.removeValue(forKey: entry.url)
                    total -= entry.bytes
                } catch {
                    continue
                }
            }
        }
        coverEntries = entries
    }

    func cachedReaderPage(_ number: Int, chapter: PocketChapter, in scope: PocketProgressScope) -> Data? {
        guard let directory = readerCacheDirectory(number, chapter: chapter, in: scope) else { return nil }
        let revision = chapter.fileLastModified ?? readerCacheRevision(in: directory)
        let url = readerCachePageURL(number, in: directory, revision: revision)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard data.count <= maximumSingleReaderPageBytes, Self.isCompleteImage(data) else {
            try? removeIfPresent(url)
            readerPageEntries?.removeValue(forKey: url)
            return nil
        }
        let now = Date.now
        if let used = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           now.timeIntervalSince(used) > 60 {
            try? files.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
        readerPageEntries?[url]?.lastUsed = now
        return data
    }

    func cacheReaderPage(_ bytes: Data, number: Int, chapter: PocketChapter, in scope: PocketProgressScope) throws {
        try Task.checkCancellation()
        guard bytes.count <= maximumSingleReaderPageBytes, Self.isCompleteImage(bytes),
              let directory = readerCacheDirectory(number, chapter: chapter, in: scope) else { return }
        let previousRevision = readerCacheRevision(in: directory)
        let revision = chapter.fileLastModified ?? previousRevision
        let url = readerCachePageURL(number, in: directory, revision: revision)
        var entries = readerPageEntries ?? indexCacheFiles(extension: "readerpage")
        try write(bytes, at: url)
        if let revision, revision != previousRevision {
            try? write(Data(revision.utf8), at: readerCacheRevisionURL(in: directory))
        }
        entries[url] = CacheEntry(url: url, bytes: Int64(bytes.count), lastUsed: .now)
        var total = entries.values.reduce(Int64.zero) { $0 + $1.bytes }
        if total > maximumReaderPageBytes || entries.count > maximumReaderPageFiles {
            var affectedDirectories: Set<URL> = []
            for entry in entries.values.sorted(by: { $0.lastUsed < $1.lastUsed }) {
                guard total > maximumReaderPageBytes || entries.count > maximumReaderPageFiles else { break }
                guard (try? removeIfPresent(entry.url)) != nil else { continue }
                entries.removeValue(forKey: entry.url)
                affectedDirectories.insert(entry.url.deletingLastPathComponent())
                total -= entry.bytes
            }
            let remaining = Set(entries.keys.map { $0.deletingLastPathComponent() })
            let emptied = affectedDirectories.subtracting(remaining)
            for directory in emptied {
                try? removeIfPresent(directory)
            }
            let remainingChapters = Set(remaining.map { $0.deletingLastPathComponent() })
            let affectedChapters = Set(emptied.map { $0.deletingLastPathComponent() })
            for directory in affectedChapters.subtracting(remainingChapters) {
                try? removeIfPresent(directory)
            }
        }
        readerPageEntries = entries
    }

    func cacheSize(in scope: PocketProgressScope) -> Int64 {
        guard let directory = cacheDirectory(in: scope),
              let contents = files.enumerator(at: directory,
                                              includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                              options: [.skipsHiddenFiles]) else { return 0 }
        return contents.compactMap { $0 as? URL }.reduce(0) { $0 + fileBytes(at: $1) }
    }

    func clearCache(in scope: PocketProgressScope) throws {
        guard let directory = cacheDirectory(in: scope) else { throw PocketMediaError.storageUnavailable }
        try removeIfPresent(directory)
        coverEntries = nil
        readerPageEntries = nil
    }

    func removeAccount(in scope: PocketProgressScope) throws {
        try clearCache(in: scope)
        guard let directory = downloadsDirectory(in: scope) else { throw PocketMediaError.storageUnavailable }
        try removeIfPresent(directory)
    }

    func downloads(in scope: PocketProgressScope) -> [PocketOfflineDownload] {
        guard let directory = downloadsDirectory(in: scope),
              let children = try? files.contentsOfDirectory(at: directory,
                                                           includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles]) else { return [] }
        return children.compactMap { child in
            guard let record = read(PocketOfflineDownload.self, at: manifestURL(in: child)),
                  child.lastPathComponent == Self.key(for: record.id) else { return nil }
            let checked = checkedRecord(record, in: child)
            if checked.isComplete != record.isComplete || checked.pagesSaved != record.pagesSaved
                || checked.bytes != record.bytes || checked.queuedAt != record.queuedAt {
                try? writeRecord(checked, in: child)
            }
            return checked
        }.sorted { $0.updated > $1.updated }
    }

    func prepareDownload(_ manga: PocketManga, chapter: PocketChapter,
                         in scope: PocketProgressScope, enqueue: Bool = false) throws -> PocketOfflineDownload {
        try Task.checkCancellation()
        guard !chapter.id.isEmpty, !chapter.isEPUB, (1...10_000).contains(chapter.pageCount) else {
            throw PocketMediaError.unsupportedChapter
        }
        guard let directory = downloadDirectory(for: chapter.id, in: scope) else {
            throw PocketMediaError.storageUnavailable
        }
        let old = read(PocketOfflineDownload.self, at: manifestURL(in: directory))
        if let old, old.chapter.pageCount != chapter.pageCount {
            // A changed page count must never reuse pages from the older copy.
            try removeIfPresent(directory)
        }
        var entry = PocketOfflineDownload(manga: manga, chapter: chapter, pagesSaved: 0, bytes: 0,
                                          isComplete: false, updated: .now)
        if let old, old.chapter.pageCount == chapter.pageCount {
            entry = checkedRecord(old, in: directory)
            entry = PocketOfflineDownload(manga: manga, chapter: chapter, pagesSaved: entry.pagesSaved,
                                          bytes: entry.bytes, isComplete: entry.isComplete, updated: .now,
                                          queuedAt: entry.queuedAt)
        }
        if enqueue, !entry.isComplete, entry.queuedAt == nil {
            entry.queuedAt = .now
        }
        try writeRecord(entry, in: directory)
        if var root = applicationDownloadsRoot() {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        }
        return entry
    }

    func savePage(_ bytes: Data, number: Int, bookID: String, in scope: PocketProgressScope) throws -> PocketOfflineDownload {
        try Task.checkCancellation()
        guard let directory = downloadDirectory(for: bookID, in: scope),
              var record = read(PocketOfflineDownload.self, at: manifestURL(in: directory)),
              record.id == bookID, !record.isComplete,
              number == record.pagesSaved + 1, number <= record.chapter.pageCount else {
            throw PocketMediaError.incompleteDownload
        }
        guard Self.isCompleteImage(bytes) else { throw PocketMediaError.invalidPage }
        let page = pageURL(number, in: directory)
        let previousBytes = fileBytes(at: page)
        try write(bytes, at: page)
        record.pagesSaved = number
        record.bytes += Int64(bytes.count) - previousBytes
        record.updated = .now
        if number == record.chapter.pageCount {
            record = checkedRecord(record, in: directory)
            guard record.isComplete else { throw PocketMediaError.incompleteDownload }
        }
        try writeRecord(record, in: directory)
        return record
    }

    func downloadedPage(_ number: Int, bookID: String, in scope: PocketProgressScope) -> Data? {
        guard number > 0, let directory = downloadDirectory(for: bookID, in: scope),
              let record = read(PocketOfflineDownload.self, at: manifestURL(in: directory)),
              record.id == bookID, record.isComplete, number <= record.chapter.pageCount else { return nil }
        let url = pageURL(number, in: directory)
        if let data = try? Data(contentsOf: url), Self.isCompleteImage(data) { return data }
        try? removeIfPresent(url)
        try? writeRecord(checkedRecord(record, in: directory), in: directory)
        return nil
    }

    func pauseDownload(bookID: String, in scope: PocketProgressScope) throws -> PocketOfflineDownload? {
        guard let directory = downloadDirectory(for: bookID, in: scope) else {
            throw PocketMediaError.storageUnavailable
        }
        guard var record = read(PocketOfflineDownload.self, at: manifestURL(in: directory)),
              record.id == bookID else { return nil }
        record.queuedAt = nil
        try writeRecord(record, in: directory)
        return record
    }

    func removeDownload(_ bookID: String, in scope: PocketProgressScope) throws {
        guard let directory = downloadDirectory(for: bookID, in: scope) else { throw PocketMediaError.storageUnavailable }
        try removeIfPresent(directory)
    }

    private func checkedRecord(_ record: PocketOfflineDownload, in directory: URL) -> PocketOfflineDownload {
        let inventory = inventory(in: directory, pageCount: record.chapter.pageCount)
        var entry = record
        entry.pagesSaved = inventory.contiguousPages
        entry.bytes = inventory.bytes
        entry.isComplete = entry.chapter.pageCount > 0 && entry.pagesSaved == entry.chapter.pageCount
        if entry.isComplete { entry.queuedAt = nil }
        return entry
    }

    private func inventory(in directory: URL, pageCount: Int) -> PageInventory {
        let children = (try? files.contentsOfDirectory(at: directory,
                                                       includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                       options: [.skipsHiddenFiles])) ?? []
        var pages = Set<Int>()
        var bytes: Int64 = 0
        for child in children where child.pathExtension == "page" {
            guard let number = Int(child.deletingPathExtension().lastPathComponent),
                  number > 0, number <= pageCount, child.lastPathComponent == "\(number).page" else { continue }
            let size = fileBytes(at: child)
            guard size > 0 else { continue }
            pages.insert(number)
            bytes += size
        }
        var contiguous = 0
        while pages.contains(contiguous + 1) { contiguous += 1 }
        return PageInventory(contiguousPages: contiguous, bytes: bytes)
    }

    private func indexCacheFiles(extension pathExtension: String) -> [URL: CacheEntry] {
        guard let root = cacheRoot(),
              let contents = files.enumerator(at: root,
                                               includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                                               options: [.skipsHiddenFiles]) else { return [:] }
        var entries: [URL: CacheEntry] = [:]
        for case let url as URL in contents where url.pathExtension == pathExtension {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true, let size = values.fileSize else { continue }
            entries[url] = CacheEntry(url: url, bytes: Int64(size), lastUsed: values.contentModificationDate ?? .distantPast)
        }
        return entries
    }

    private func cacheRoot() -> URL? {
        files.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: "KomangaPocketMedia.v1", directoryHint: .isDirectory)
    }

    private func applicationDownloadsRoot() -> URL? {
        files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "KomangaPocketDownloads.v1", directoryHint: .isDirectory)
    }

    private func cacheDirectory(in scope: PocketProgressScope) -> URL? {
        cacheRoot()?.appending(path: Self.key(for: scope), directoryHint: .isDirectory)
    }

    private func downloadsDirectory(in scope: PocketProgressScope) -> URL? {
        applicationDownloadsRoot()?.appending(path: Self.key(for: scope), directoryHint: .isDirectory)
    }

    private func coverURL(for seriesID: String, in scope: PocketProgressScope) -> URL? {
        cacheDirectory(in: scope)?.appending(path: "Covers", directoryHint: .isDirectory)
            .appending(path: "\(Self.key(for: seriesID)).cover")
    }

    private func chapterIndexURL(for mangaID: String, in directory: URL) -> URL {
        directory.appending(path: "Chapters", directoryHint: .isDirectory)
            .appending(path: "\(Self.key(for: mangaID)).json")
    }

    private func readerCacheDirectory(_ number: Int, chapter: PocketChapter, in scope: PocketProgressScope) -> URL? {
        guard number > 0, number <= chapter.pageCount, !chapter.id.isEmpty,
              let root = cacheDirectory(in: scope) else { return nil }
        return root.appending(path: "ReaderPages", directoryHint: .isDirectory)
            .appending(path: "\(Self.key(for: chapter.id))-\(chapter.pageCount)", directoryHint: .isDirectory)
    }

    private func readerCacheRevisionURL(in directory: URL) -> URL {
        directory.appending(path: "version")
    }

    private func readerCacheRevision(in directory: URL) -> String? {
        try? String(contentsOf: readerCacheRevisionURL(in: directory), encoding: .utf8)
    }

    private func readerCachePageURL(_ number: Int, in directory: URL, revision: String?) -> URL {
        directory.appending(path: revision.map { Self.key(for: $0) } ?? "unversioned", directoryHint: .isDirectory)
            .appending(path: "\(number).readerpage")
    }

    private func downloadDirectory(for bookID: String, in scope: PocketProgressScope) -> URL? {
        downloadsDirectory(in: scope)?.appending(path: Self.key(for: bookID), directoryHint: .isDirectory)
    }

    private func manifestURL(in directory: URL) -> URL { directory.appending(path: "manifest.json") }

    private func pageURL(_ page: Int, in directory: URL) -> URL { directory.appending(path: "\(page).page") }

    private static func key(for scope: PocketProgressScope) -> String {
        "\(key(for: scope.server.absoluteString))-\(key(for: scope.accountID))"
    }

    private static func key(for value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func isCompleteImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return false }
        return CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    private func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func writeRecord(_ record: PocketOfflineDownload, in directory: URL) throws {
        try write(JSONEncoder().encode(record), at: manifestURL(in: directory))
    }

    private func write(_ bytes: Data, at url: URL) throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func removeIfPresent(_ url: URL) throws {
        if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
    }

    private func fileBytes(at url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true else { return 0 }
        return Int64(values.fileSize ?? 0)
    }
}

enum PocketMediaError: LocalizedError {
    case storageUnavailable
    case unsupportedChapter
    case invalidPage
    case incompleteDownload

    var errorDescription: String? {
        switch self {
        case .storageUnavailable: "无法访问本机存储。"
        case .unsupportedChapter: "这一章没有可下载的漫画页。"
        case .invalidPage: "服务器返回的页图不完整，请重试。"
        case .incompleteDownload: "下载文件不完整，请重试。"
        }
    }
}
