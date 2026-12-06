import Foundation

struct KomgaCatalogPage<Entry: Decodable & Sendable>: Decodable, Sendable {
    let content: [Entry]
    let number: Int?
    let last: Bool?
    let totalPages: Int?
    let totalElements: Int?

    func nextPage(after requestedPage: Int) throws -> Int? {
        if let number, number != requestedPage {
            throw KomgaConnectionError.invalidResponse
        }
        guard !content.isEmpty, last != true, requestedPage < Int(Int32.max) else { return nil }
        let nextPage = requestedPage + 1
        if let totalPages {
            return nextPage < totalPages ? nextPage : nil
        }
        return last == false ? nextPage : nil
    }
}

struct KomgaSeriesRecord: Decodable, Sendable {
    struct Metadata: Decodable, Sendable {
        let title: String
        let summary: String
        let tags: [String]?
        let titleSort: String?
    }

    struct BooksMetadata: Decodable, Sendable {
        struct Author: Decodable, Sendable {
            let name: String
            let role: String

            static func displayNames(_ authors: [Author]) -> String {
                names(authors, preferWriters: true).joined(separator: "、")
            }

            static func names(_ authors: [Author], preferWriters: Bool = false) -> [String] {
                let writers = authors.filter { $0.role.caseInsensitiveCompare("writer") == .orderedSame }
                let names = (preferWriters && !writers.isEmpty ? writers : authors).map(\.name)
                var seen: Set<String> = []
                return names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && seen.insert($0).inserted }
            }
        }

        let authors: [Author]
        let summary: String
        let tags: [String]?
    }

    let id: String
    let name: String
    let libraryId: String
    let metadata: Metadata
    let booksMetadata: BooksMetadata?
    let booksCount: Int?
    let booksReadCount: Int?
    let booksInProgressCount: Int?
    let deleted: Bool?
    let lastModified: String?

    var catalogLastModified: Date? {
        guard let lastModified else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(lastModified))
            ?? (try? Date.ISO8601FormatStyle().parse(lastModified))
    }

    func manga(libraryName: String, cover: PocketArtwork?) -> PocketManga {
        PocketManga(
            id: id,
            title: metadata.title.isEmpty ? name : metadata.title,
            author: BooksMetadata.Author.displayNames(booksMetadata?.authors ?? []),
            summary: metadata.summary.isEmpty ? booksMetadata?.summary ?? "" : metadata.summary,
            libraryName: libraryName,
            cover: cover,
            featured: nil,
            tags: tags,
            readingStatus: readingStatus,
            bookCount: booksCount,
            authors: BooksMetadata.Author.names(booksMetadata?.authors ?? []),
            catalogSortTitle: metadata.titleSort.flatMap { $0.isEmpty || $0 == metadata.title ? nil : $0 }
        )
    }

    private var tags: [String] {
        let values = (metadata.tags ?? []) + (booksMetadata?.tags ?? [])
        return Set(values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var readingStatus: PocketMangaReadingStatus? {
        guard let booksCount, booksCount > 0,
              let booksReadCount, let booksInProgressCount else { return nil }
        if booksReadCount >= booksCount { return .read }
        if booksReadCount > 0 || booksInProgressCount > 0 { return .inProgress }
        return .unread
    }
}

struct KomgaBookRecord: Decodable, Sendable {
    struct Metadata: Decodable, Sendable {
        let title: String
        let authors: [KomgaSeriesRecord.BooksMetadata.Author]?
    }

    struct Media: Decodable, Sendable {
        let pagesCount: Int
        let mediaType: String?
        let epubDivinaCompatible: Bool?

        var isEPUB: Bool { mediaType == "application/epub+zip" }
    }

    struct Progress: Decodable, Sendable {
        let page: Int
        let completed: Bool
        let readDate: String?

        var serverProgress: PocketServerProgress {
            PocketServerProgress(page: page, completed: completed, readDate: readDate)
        }
    }

    let id: String
    let name: String
    let seriesId: String
    let seriesTitle: String
    let libraryId: String
    let deleted: Bool
    let metadata: Metadata
    let media: Media
    let readProgress: Progress?
    let fileLastModified: String?
    let fileHash: String?
    let sizeBytes: Int64?

    var chapter: PocketChapter {
        let pageCount = max(0, media.pagesCount)
        let currentPage = readProgress.flatMap { progress in
            progress.page > 0 && progress.page <= pageCount ? progress.page : nil
        }

        return PocketChapter(
            id: id,
            title: metadata.title.isEmpty ? name : metadata.title,
            pageCount: pageCount,
            currentPage: currentPage,
            isRead: readProgress?.completed == true,
            serverProgress: readProgress?.serverProgress,
            hasServerProgressSnapshot: true,
            isEPUB: media.isEPUB,
            epubDivinaCompatible: media.epubDivinaCompatible,
            fileLastModified: fileLastModified,
            fileSizeBytes: sizeBytes,
            fileHash: fileHash
        )
    }

    func continuingManga(libraryName: String) -> PocketManga {
        PocketManga(
            id: seriesId,
            title: seriesTitle.isEmpty ? chapter.title : seriesTitle,
            author: KomgaSeriesRecord.BooksMetadata.Author.displayNames(metadata.authors ?? []),
            summary: "",
            libraryName: libraryName,
            cover: .coverReference(seriesId),
            featured: chapter,
            authors: KomgaSeriesRecord.BooksMetadata.Author.names(metadata.authors ?? [])
        )
    }
}

struct KomgaBookProgressRecord: Decodable, Sendable {
    let id: String
    let readProgress: KomgaBookRecord.Progress?
}

struct KomgaBookProgressUpdate: Encodable, Sendable {
    let page: Int?
    let completed: Bool?

    init(page: Int, completed: Bool) {
        self.page = completed ? nil : page
        self.completed = completed ? true : nil
    }
}

private struct KomgaIsFalse: Encodable, Sendable {
    let `operator` = "isFalse"
}

struct KomgaAvailableSeriesQuery: Encodable, Sendable {
    private struct Condition: Encodable, Sendable {
        let deleted = KomgaIsFalse()
    }

    private let condition = Condition()

    init() {}
}

struct KomgaBooksInProgressQuery: Encodable, Sendable {
    private struct ReadStatus: Encodable, Sendable {
        let `operator` = "is"
        let value = "IN_PROGRESS"
    }

    private struct Filter: Encodable, Sendable {
        let readStatus: ReadStatus?
        let deleted: KomgaIsFalse?
    }

    private struct Condition: Encodable, Sendable {
        let allOf = [
            Filter(readStatus: ReadStatus(), deleted: nil),
            Filter(readStatus: nil, deleted: KomgaIsFalse())
        ]
    }

    private let condition = Condition()

    init() {}
}

struct KomgaSeriesBooksQuery: Encodable, Sendable {
    struct Condition: Encodable, Sendable {
        struct SeriesID: Encodable, Sendable {
            let `operator` = "is"
            let value: String
        }

        let seriesId: SeriesID
    }

    let condition: Condition

    init(seriesID: String) {
        condition = Condition(seriesId: Condition.SeriesID(value: seriesID))
    }
}
