import Foundation

struct PocketManga: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let author: String
    let summary: String
    let libraryName: String
    let cover: PocketArtwork?
    let featured: PocketChapter?
    var tags: [String]? = nil
    var readingStatus: PocketMangaReadingStatus? = nil
    var bookCount: Int? = nil
    var authors: [String]? = nil
    var catalogSortTitle: String? = nil

    func featuring(_ chapter: PocketChapter?) -> PocketManga {
        PocketManga(
            id: id, title: title, author: author, summary: summary, libraryName: libraryName, cover: cover, featured: chapter,
            tags: tags, readingStatus: readingStatus, bookCount: bookCount, authors: authors, catalogSortTitle: catalogSortTitle
        )
    }

    var currentReadingStatus: PocketMangaReadingStatus? {
        featured?.hasReadingPosition == true ? .inProgress : readingStatus
    }

    var authorsForBrowsing: [String] {
        authors ?? (author.isEmpty ? [] : [author])
    }
}

enum PocketMangaReadingStatus: String, Codable, CaseIterable, Sendable {
    case unread, inProgress, read
}

enum PocketRecentSeriesFeed: String, Sendable {
    case added = "new"
    case updated
}

struct PocketServerCollection: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let name: String
}

struct PocketDownloadRevision: Codable, Hashable, Sendable {
    let fileHash: String?
    let fileLastModified: String?
    let fileSizeBytes: Int64?
}

struct PocketChapter: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let pageCount: Int
    let currentPage: Int?
    let isRead: Bool
    var serverProgress: PocketServerProgress? = nil
    var hasServerProgressSnapshot = false
    var isEPUB = false
    var epubDivinaCompatible: Bool? = nil
    var epubProgression: Double? = nil
    var fileLastModified: String? = nil
    var fileSizeBytes: Int64? = nil
    var fileHash: String? = nil

    var hasReadingPosition: Bool { !isRead && ((currentPage ?? 0) > 0 || (epubProgression ?? 0) > 0) }

    var usesEPUBReader: Bool { isEPUB && epubDivinaCompatible != true }
    var usesImagePages: Bool { !usesEPUBReader && pageCount > 0 }
    var isReadable: Bool { usesEPUBReader || usesImagePages }

    var downloadRevision: PocketDownloadRevision? {
        let hash = fileHash?.trimmingCharacters(in: .whitespacesAndNewlines)
        let timestamp = fileLastModified?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonemptyHash = hash.flatMap { $0.isEmpty ? nil : $0 }
        let nonemptyTimestamp = timestamp.flatMap { $0.isEmpty ? nil : $0 }
        guard nonemptyHash != nil || nonemptyTimestamp != nil else { return nil }
        return PocketDownloadRevision(fileHash: nonemptyHash, fileLastModified: nonemptyTimestamp,
                                      fileSizeBytes: fileSizeBytes)
    }

    func showing(page: Int?, isRead: Bool? = nil) -> PocketChapter {
        PocketChapter(
            id: id, title: title, pageCount: pageCount, currentPage: page, isRead: isRead ?? self.isRead,
            serverProgress: serverProgress, hasServerProgressSnapshot: hasServerProgressSnapshot,
            isEPUB: isEPUB, epubDivinaCompatible: epubDivinaCompatible, epubProgression: epubProgression,
            fileLastModified: fileLastModified, fileSizeBytes: fileSizeBytes, fileHash: fileHash
        )
    }
}

struct PocketCatalogPage: Sendable {
    let items: [PocketManga]
    let nextPage: Int?
    let totalCount: Int?
}

struct PocketCatalogChange: Sendable {
    let item: PocketManga
    let lastModified: Date
    let isDeleted: Bool
}

struct PocketCatalogChangesPage: Sendable {
    let changes: [PocketCatalogChange]
    let nextPage: Int?
}

struct PocketCatalogDelta {
    private let cutoff: Date
    private var changes: [String: PocketCatalogChange] = [:]
    private(set) var watermark: Date

    init(watermark: Date) {
        self.watermark = watermark
        cutoff = watermark.addingTimeInterval(-15)
    }

    mutating func apply(_ page: PocketCatalogChangesPage) -> Int? {
        for change in page.changes where change.lastModified >= cutoff {
            watermark = max(watermark, change.lastModified)
            if let previous = changes[change.item.id], previous.lastModified >= change.lastModified { continue }
            changes[change.item.id] = change
        }
        // The server sorts by descending lastModified. Keep the boundary second in the next scan.
        guard let last = page.changes.last, last.lastModified >= cutoff else { return nil }
        return page.nextPage
    }

    func merged(with items: [PocketManga]) -> [PocketManga] {
        if changes.isEmpty { return items }
        var byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, change) in changes {
            byID[id] = change.isDeleted ? nil : change.item
        }
        return Self.ordered(Array(byID.values))
    }

    static func ordered(_ items: [PocketManga]) -> [PocketManga] {
        items.sorted { lhs, rhs in
            let comparison = (lhs.catalogSortTitle ?? lhs.title).localizedStandardCompare(rhs.catalogSortTitle ?? rhs.title)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            let titleComparison = lhs.title.localizedStandardCompare(rhs.title)
            return titleComparison == .orderedSame ? lhs.id < rhs.id : titleComparison == .orderedAscending
        }
    }
}

enum PocketArtwork: Codable, Hashable, Sendable {
    case bytes(Data)
    case coverReference(String)
    case coverTile(Int)
    case pageTile(Int)
}

enum PocketDemoScreen: String {
    case home, library, detail, reader, me

    static var launchSelection: Self? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let key = arguments.firstIndex(of: "--pocket-preview"), arguments.indices.contains(key + 1) {
            return Self(rawValue: arguments[key + 1])
        }
        #endif
        return nil
    }
}

enum PocketDemoCatalog {
    static let libraryName = "演示漫画库"

    static let chapters = [
        PocketChapter(id: "demo-rain-1", title: "第 1 话　有雨的站台", pageCount: 2, currentPage: 2, isRead: true),
        PocketChapter(id: "demo-rain-2", title: "第 2 话　雨后电车", pageCount: 2, currentPage: 1, isRead: false)
    ]

    static let manga: [PocketManga] = [
        PocketManga(id: "demo-rain", title: "雨后电车", author: "森川遥", summary: "雨停之前，他们搭上了同一班电车。一段路的时间，陌生人各自看着车窗外亮起来的街道。", libraryName: libraryName, cover: .coverTile(0), featured: chapters[1]),
        PocketManga(id: "demo-post", title: "山间邮局", author: "白石铃", summary: "一间藏在山坡下的小邮局，收留了寄错地址的信。", libraryName: libraryName, cover: .coverTile(1), featured: nil),
        PocketManga(id: "demo-ferry", title: "夜航", author: "夏目岚", summary: "最后一班渡轮驶向天亮前的港口。", libraryName: libraryName, cover: .coverTile(2), featured: nil),
        PocketManga(id: "demo-diner", title: "海边食堂", author: "野田绫", summary: "临海的小食堂，在每天涨潮时点起门口的灯。", libraryName: libraryName, cover: .coverTile(3), featured: nil),
        PocketManga(id: "demo-paper", title: "纸月亮", author: "藤井柊", summary: "她把一路见过的月亮剪成纸，放进信封。", libraryName: libraryName, cover: .coverTile(4), featured: nil),
        PocketManga(id: "demo-sky", title: "青空来信", author: "朝仓悠", summary: "夏天结束前，一封信到了教学楼屋顶。", libraryName: libraryName, cover: .coverTile(5), featured: nil)
    ]
}
