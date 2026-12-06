import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PocketCachedCatalog: Codable, Sendable {
    let items: [PocketManga]
    let updated: Date
    var watermark: Date? = nil
    var lastFullRefresh: Date? = nil
    var libraries: [String: String]? = nil
}

struct PocketOfflinePageReceipt: Codable, Equatable, Sendable {
    let bytes: Int64
    let checksum: Data
    var modified: Date?
}

struct PocketOfflineDownload: Codable, Equatable, Identifiable, Sendable {
    let manga: PocketManga
    let chapter: PocketChapter
    var pagesSaved: Int
    var bytes: Int64
    var isComplete: Bool
    var updated: Date
    var queuedAt: Date? = nil
    var revision: PocketDownloadRevision? = nil
    var generation: UUID? = nil
    var pageReceipts: [Int: PocketOfflinePageReceipt]? = nil
    var invalidPages: Set<Int>? = nil
    var obsolete: Bool? = nil

    var id: String { chapter.id }
    var isLegacy: Bool { generation == nil || revision == nil }
    var isDamaged: Bool { invalidPages?.isEmpty == false }
    var isObsolete: Bool { obsolete == true }

    var nextMissingPage: Int? {
        guard !isLegacy, !isObsolete, chapter.pageCount > 0, let pageReceipts else { return nil }
        return (1...chapter.pageCount).first { pageReceipts[$0] == nil || invalidPages?.contains($0) == true }
    }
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

    private struct ManifestStamp: Equatable {
        let fileNumber: UInt64
        let bytes: UInt64
        let modified: Date
    }

    private let files = FileManager.default
    private let storageRoot: URL?
    private let maximumCoverBytes: Int64 = 96 * 1_024 * 1_024
    private let maximumCoverFiles = 800
    private let maximumSingleCoverBytes = 4 * 1_024 * 1_024
    private let maximumCatalogBytes = 32 * 1_024 * 1_024
    private let maximumReaderPageBytes: Int64 = 384 * 1_024 * 1_024
    private let maximumReaderPageFiles = 1_200
    private let maximumSingleReaderPageBytes = 24 * 1_024 * 1_024
    private var coverEntries: [URL: CacheEntry]?
    private var readerPageEntries: [URL: CacheEntry]?
    private var lastReadManifest: (url: URL, stamp: ManifestStamp, record: PocketOfflineDownload)?

    init(storageRoot: URL? = nil) {
        self.storageRoot = storageRoot
    }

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
            return checkedRecordAndPersistChanges(record, in: child)
        }.sorted { $0.updated > $1.updated }
    }

    func download(bookID: String, in scope: PocketProgressScope) -> PocketOfflineDownload? {
        guard let directory = downloadDirectory(for: bookID, in: scope),
              let record = read(PocketOfflineDownload.self, at: manifestURL(in: directory)),
              record.id == bookID else { return nil }
        return checkedRecordAndPersistChanges(record, in: directory)
    }

    func prepareDownload(_ manga: PocketManga, chapter: PocketChapter,
                         in scope: PocketProgressScope, enqueue: Bool = false) throws -> PocketOfflineDownload {
        try Task.checkCancellation()
        guard !chapter.id.isEmpty, chapter.usesImagePages, (1...10_000).contains(chapter.pageCount) else {
            throw PocketMediaError.unsupportedChapter
        }
        guard let revision = chapter.downloadRevision else { throw PocketMediaError.revisionUnavailable }
        guard let directory = downloadDirectory(for: chapter.id, in: scope) else {
            throw PocketMediaError.storageUnavailable
        }
        let old = try readDownloadManifest(in: directory)
        var entry: PocketOfflineDownload
        if let old, old.id == chapter.id, !old.isLegacy, !old.isObsolete,
           old.revision == revision, old.chapter.pageCount == chapter.pageCount {
            let checked = checkedRecord(old, in: directory)
            entry = PocketOfflineDownload(manga: manga, chapter: chapter, pagesSaved: checked.pagesSaved,
                                          bytes: checked.bytes, isComplete: checked.isComplete, updated: .now,
                                          queuedAt: checked.queuedAt, revision: revision,
                                          generation: checked.generation, pageReceipts: checked.pageReceipts,
                                          invalidPages: checked.invalidPages)
        } else {
            // A different version gets a new directory. This atomically switches the
            // active manifest without touching either legacy files or an old generation.
            entry = PocketOfflineDownload(manga: manga, chapter: chapter, pagesSaved: 0, bytes: 0,
                                          isComplete: false, updated: .now, revision: revision,
                                          generation: UUID(), pageReceipts: [:])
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

    func savePage(_ bytes: Data, number: Int, bookID: String, generation: UUID,
                  in scope: PocketProgressScope) throws -> PocketOfflineDownload {
        try Task.checkCancellation()
        guard let directory = downloadDirectory(for: bookID, in: scope),
              var record = read(PocketOfflineDownload.self, at: manifestURL(in: directory)),
              record.id == bookID, record.generation == generation, !record.isLegacy, !record.isObsolete else {
            throw PocketMediaError.revisionChanged
        }
        guard number > 0, number <= record.chapter.pageCount else { throw PocketMediaError.incompleteDownload }
        guard Self.isCompleteImage(bytes, decodePixels: true) else { throw PocketMediaError.invalidPage }
        let checksum = Data(SHA256.hash(data: bytes))
        let page = pageURL(number, in: pageDirectory(for: record, under: directory))
        if let existing = record.pageReceipts?[number], record.invalidPages?.contains(number) != true {
            guard checksum == existing.checksum else { throw PocketMediaError.incompleteDownload }
            if let data = try? Data(contentsOf: page), Self.matches(data, receipt: existing) { return record }
            record = markingInvalid(number, in: record, under: directory)
        }
        guard number == record.nextMissingPage else { throw PocketMediaError.incompleteDownload }

        try write(bytes, at: page)
        let modified = try? page.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        record.pageReceipts?[number] = PocketOfflinePageReceipt(bytes: Int64(bytes.count), checksum: checksum,
                                                               modified: modified)
        record.invalidPages?.remove(number)
        if record.invalidPages?.isEmpty == true { record.invalidPages = nil }
        record.pagesSaved += 1
        record.bytes += Int64(bytes.count)
        record.updated = .now
        if record.pagesSaved == record.chapter.pageCount {
            record = checkedRecord(record, in: directory)
        }
        // The manifest is the commit for this page. If this write fails, a
        // previously uncommitted file is ignored and retried on the next run.
        try writeRecord(record, in: directory)
        return record
    }

    func downloadedPage(_ number: Int, bookID: String, in scope: PocketProgressScope,
                        expectedRevision: PocketDownloadRevision? = nil, allowsLegacy: Bool = true,
                        expectedPageCount: Int? = nil) -> Data? {
        readDownloadPage(number, bookID: bookID, in: scope, expectedRevision: expectedRevision,
                         allowsLegacy: allowsLegacy, expectedPageCount: expectedPageCount).data
    }

    func readDownloadPage(_ number: Int, bookID: String, in scope: PocketProgressScope,
                          expectedRevision: PocketDownloadRevision?, allowsLegacy: Bool,
                          expectedPageCount: Int? = nil)
        -> (data: Data?, updated: PocketOfflineDownload?, hasDownload: Bool) {
        guard let directory = downloadDirectory(for: bookID, in: scope) else {
            return (nil, nil, false)
        }
        let manifest = manifestURL(in: directory)
        guard let record = readManifestForPage(at: manifest), record.id == bookID else {
            return (nil, nil, files.fileExists(atPath: manifest.path))
        }
        let revision = record.isLegacy ? record.chapter.downloadRevision : record.revision
        guard number > 0, number <= record.chapter.pageCount,
              record.invalidPages?.contains(number) != true,
              expectedPageCount == nil || expectedPageCount == record.chapter.pageCount,
              expectedRevision == nil || expectedRevision == revision,
              allowsLegacy || (!record.isLegacy && !record.isObsolete && expectedRevision != nil) else {
            return (nil, nil, true)
        }
        let receipt = record.pageReceipts?[number]
        guard record.isLegacy || receipt != nil else { return (nil, nil, true) }
        let url = pageURL(number, in: pageDirectory(for: record, under: directory))
        do {
            let data = try Data(contentsOf: url)
            if receipt.map({ Self.matches(data, receipt: $0) }) ?? Self.isCompleteImage(data) {
                return (data, nil, true)
            }
        } catch let error as CocoaError {
            guard receipt != nil, [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) else {
                return (nil, nil, true)
            }
        } catch {
            return (nil, nil, true)
        }

        let damaged = markingInvalid(number, in: record, under: directory)
        try? writeRecord(damaged, in: directory)
        return (nil, damaged, true)
    }

    func markDownloadObsolete(bookID: String, generation: UUID?,
                              in scope: PocketProgressScope) throws -> PocketOfflineDownload? {
        guard let directory = downloadDirectory(for: bookID, in: scope),
              var record = read(PocketOfflineDownload.self, at: manifestURL(in: directory)),
              record.id == bookID, record.generation == generation else { return nil }
        if record.isObsolete { return record }
        record.obsolete = true
        record.isComplete = false
        record.queuedAt = nil
        record.updated = .now
        try writeRecord(record, in: directory)
        return record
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

    private func checkedRecordAndPersistChanges(_ record: PocketOfflineDownload, in directory: URL) -> PocketOfflineDownload {
        var checked = checkedRecord(record, in: directory)
        if checked != record {
            checked.updated = .now
            try? writeRecord(checked, in: directory)
        }
        return checked
    }

    private func markingInvalid(_ number: Int, in record: PocketOfflineDownload, under directory: URL) -> PocketOfflineDownload {
        var damaged = record
        damaged.invalidPages = (record.invalidPages ?? []).union([number])
        damaged.isComplete = false
        damaged.updated = .now
        if let receipt = record.pageReceipts?[number] {
            damaged.pagesSaved = max(0, record.pagesSaved - 1)
            damaged.bytes = max(0, record.bytes - receipt.bytes)
            return damaged
        }
        return checkedRecord(damaged, in: directory)
    }

    private func checkedRecord(_ record: PocketOfflineDownload, in directory: URL) -> PocketOfflineDownload {
        var entry = record
        let pages = pageDirectory(for: record, under: directory)
        let resourceKeys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]
        let children: [URL]
        do {
            children = try files.contentsOfDirectory(at: pages, includingPropertiesForKeys: resourceKeys,
                                                     options: [.skipsHiddenFiles])
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            children = []
        } catch {
            return entry
        }

        var localFiles: [Int: URL] = [:]
        for child in children where child.pathExtension == "page" {
            guard let number = Int(child.deletingPathExtension().lastPathComponent),
                  number > 0, number <= record.chapter.pageCount,
                  child.lastPathComponent == "\(number).page" else { continue }
            localFiles[number] = child
        }

        var invalid = record.invalidPages ?? []
        var saved = 0
        var bytes: Int64 = 0
        if record.isLegacy {
            // Old downloads have no checksums or trusted version. Keep their files
            // readable as snapshots and validate individual pages when opened.
            for (number, file) in localFiles where !invalid.contains(number) {
                let size = fileBytes(at: file)
                guard size > 0 else { invalid.insert(number); continue }
                bytes += size
                saved += 1
            }
            entry.queuedAt = nil
        } else if var receipts = record.pageReceipts {
            for (number, receipt) in receipts where number > 0 && number <= record.chapter.pageCount {
                guard !invalid.contains(number) else { continue }
                guard let url = localFiles[number],
                      let attributes = try? url.resourceValues(forKeys: Set(resourceKeys)),
                      attributes.isRegularFile == true, let size = attributes.fileSize,
                      Int64(size) == receipt.bytes else { invalid.insert(number); continue }
                // An unchanged size and timestamp needs no page read for a list refresh.
                // Each individual page is still checked against its checksum on access.
                if let modified = attributes.contentModificationDate, modified != receipt.modified {
                    guard let data = try? Data(contentsOf: url), Self.matches(data, receipt: receipt) else {
                        invalid.insert(number)
                        continue
                    }
                    receipts[number]?.modified = modified
                }
                bytes += receipt.bytes
                saved += 1
            }
            entry.pageReceipts = receipts
        }

        entry.invalidPages = invalid.isEmpty ? nil : invalid
        entry.pagesSaved = saved
        entry.bytes = bytes
        entry.isComplete = !entry.isObsolete && !entry.isDamaged
            && entry.chapter.pageCount > 0 && entry.pagesSaved == entry.chapter.pageCount
        if entry.isComplete || entry.isObsolete { entry.queuedAt = nil }
        return entry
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
        (storageRoot ?? files.urls(for: .cachesDirectory, in: .userDomainMask).first)?
            .appending(path: "KomangaPocketMedia.v1", directoryHint: .isDirectory)
    }

    private func applicationDownloadsRoot() -> URL? {
        (storageRoot ?? files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)?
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

    private func pageDirectory(for record: PocketOfflineDownload, under directory: URL) -> URL {
        guard let generation = record.generation else { return directory }
        return directory.appending(path: "generations", directoryHint: .isDirectory)
            .appending(path: generation.uuidString, directoryHint: .isDirectory)
    }

    private func pageURL(_ page: Int, in directory: URL) -> URL { directory.appending(path: "\(page).page") }

    private static func matches(_ data: Data, receipt: PocketOfflinePageReceipt) -> Bool {
        Int64(data.count) == receipt.bytes && Data(SHA256.hash(data: data)) == receipt.checksum
    }

    private static func key(for scope: PocketProgressScope) -> String {
        "\(key(for: scope.server.absoluteString))-\(key(for: scope.accountID))"
    }

    private static func key(for value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func isCompleteImage(_ data: Data, decodePixels: Bool = false) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return false }
        guard decodePixels else { return true }

        // ImageIO also reports complete for JPEG and PNG files with missing end markers.
        switch CGImageSourceGetType(source) as String? {
        case UTType.jpeg.identifier:
            guard hasJPEGEndMarker(data) else { return false }
        case UTType.png.identifier:
            let endChunk: [UInt8] = [0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82]
            guard data.suffix(endChunk.count).elementsEqual(endChunk) else { return false }
        default:
            break
        }

        // A CGImage may still be returned for undecodable data. Require accessible pixels
        // before issuing the page receipt that later reads use to check the stored bytes.
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              let pixels = image.dataProvider?.data else { return false }
        let (required, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        return !overflow && required > 0 && CFDataGetLength(pixels) >= required
    }

    private static func hasJPEGEndMarker(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard bytes.count > 2, bytes[0] == 0xff, bytes[1] == 0xd8 else { return false }
            var offset = 2
            var inScan = false
            var sawScan = false
            while offset < bytes.count {
                if inScan {
                    guard let marker = bytes[offset...].firstIndex(of: 0xff) else { return false }
                    offset = marker
                }
                guard bytes[offset] == 0xff else { return false }
                repeat { offset += 1 } while offset < bytes.count && bytes[offset] == 0xff
                guard offset < bytes.count else { return false }
                let marker = bytes[offset]
                offset += 1

                switch marker {
                case 0xd9: return sawScan
                case 0xd8: return false
                case 0x00, 0xd0...0xd7:
                    guard inScan else { return false }
                    continue
                case 0x01: continue
                default: break
                }

                // Skip length-delimited segments such as EXIF, which can contain a thumbnail EOI.
                guard bytes.count - offset >= 2 else { return false }
                let segmentLength = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
                guard segmentLength >= 2, segmentLength <= bytes.count - offset else { return false }
                offset += segmentLength
                // Define Number of Lines can occur within a scan.
                if marker != 0xdc { inScan = marker == 0xda }
                sawScan = sawScan || inScan
            }
            return false
        }
    }

    private func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func writeRecord(_ record: PocketOfflineDownload, in directory: URL) throws {
        let url = manifestURL(in: directory)
        try write(JSONEncoder().encode(record), at: url)
        if lastReadManifest?.url == url { lastReadManifest = nil }
    }

    private func readManifestForPage(at url: URL) -> PocketOfflineDownload? {
        guard let attributes = try? files.attributesOfItem(atPath: url.path),
              let fileNumber = attributes[.systemFileNumber] as? NSNumber,
              let bytes = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else {
            return read(PocketOfflineDownload.self, at: url)
        }
        // A manifest write replaces the file atomically, including writes from another store instance.
        let stamp = ManifestStamp(fileNumber: fileNumber.uint64Value, bytes: bytes.uint64Value, modified: modified)
        if let lastReadManifest, lastReadManifest.url == url, lastReadManifest.stamp == stamp {
            return lastReadManifest.record
        }
        guard let record = read(PocketOfflineDownload.self, at: url) else { return nil }
        lastReadManifest = (url, stamp, record)
        return record
    }

    private func readDownloadManifest(in directory: URL) throws -> PocketOfflineDownload? {
        let data: Data
        do {
            data = try Data(contentsOf: manifestURL(in: directory))
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return nil
        }
        return try JSONDecoder().decode(PocketOfflineDownload.self, from: data)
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
    case revisionUnavailable
    case revisionChanged

    var errorDescription: String? {
        switch self {
        case .storageUnavailable: "无法访问本机存储。"
        case .unsupportedChapter: "这一章没有可下载的漫画页。"
        case .invalidPage: "服务器返回的页图不完整，请重试。"
        case .incompleteDownload: "下载文件不完整，请重试。"
        case .revisionUnavailable: "Komga 未提供可确认的文件版本，请刷新章节后重试。"
        case .revisionChanged: "服务器上的章节已更新，请重新下载。"
        }
    }
}
