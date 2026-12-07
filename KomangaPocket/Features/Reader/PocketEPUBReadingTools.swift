import Foundation
@preconcurrency import ReadiumShared

struct PocketEPUBBookmark: Codable, Identifiable {
    let id: UUID
    let locator: KomgaEPUBLocator
    let date: Date
    private let nativeLocatorData: Data?

    var nativeLocator: Locator? {
        guard let nativeLocatorData else { return nil }
        return try? Locator(jsonData: nativeLocatorData)
    }

    init(locator: KomgaEPUBLocator, nativeLocator: Locator? = nil, id: UUID = UUID(), date: Date = .now) {
        self.id = id
        self.locator = locator
        self.date = date
        nativeLocatorData = try? nativeLocator?.jsonData()
    }
}

enum PocketEPUBAnnotationStyle: String, Codable {
    case highlight, underline
}

struct PocketEPUBAnnotation: Codable, Identifiable {
    let id: UUID
    let date: Date
    let selectedText: String
    var note: String
    var style: PocketEPUBAnnotationStyle?
    private let locatorData: Data

    var locator: Locator? { try? Locator(jsonData: locatorData) }

    init?(locator: Locator, note: String = "", id: UUID = UUID(), date: Date = .now, style: PocketEPUBAnnotationStyle? = nil) {
        guard let text = locator.text.highlight?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let locatorData = try? locator.jsonData() else { return nil }
        self.id = id
        self.date = date
        self.note = note
        self.style = style
        selectedText = text
        self.locatorData = locatorData
    }
}

@MainActor
struct PocketEPUBBookmarkStore {
    private let storage: PocketEPUBReadingList<PocketEPUBBookmark>

    init(scope: PocketProgressScope, bookID: String, defaults: UserDefaults = .standard) {
        storage = .init(kind: "bookmarks", scope: scope, bookID: bookID, defaults: defaults)
    }

    func load() -> [PocketEPUBBookmark] { storage.load() }

    func save(_ bookmarks: [PocketEPUBBookmark]) { storage.save(bookmarks) }
}

@MainActor
struct PocketEPUBAnnotationStore {
    private let storage: PocketEPUBReadingList<PocketEPUBAnnotation>

    init(scope: PocketProgressScope, bookID: String, defaults: UserDefaults = .standard) {
        storage = .init(kind: "annotations", scope: scope, bookID: bookID, defaults: defaults)
    }

    func load() -> [PocketEPUBAnnotation] { storage.load() }

    func save(_ annotations: [PocketEPUBAnnotation]) { storage.save(annotations) }
}

@MainActor
private struct PocketEPUBReadingList<Entry: Codable> {
    private let defaults: UserDefaults
    private let key: String

    init(kind: String, scope: PocketProgressScope, bookID: String, defaults: UserDefaults) {
        self.defaults = defaults
        let identity = [scope.server.absoluteString, scope.accountID, bookID]
            .map { Data($0.utf8).base64EncodedString() }
            .joined(separator: ".")
        key = "komanga.epub.\(kind).v1.\(identity)"
    }

    func load() -> [Entry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    func save(_ entries: [Entry]) {
        if entries.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: key)
        }
    }
}

struct PocketEPUBSearchHit: Identifiable {
    let id: Int
    let locator: Locator
    let snippet: String
}

@MainActor
enum PocketEPUBTextSearch {
    static let resultLimit = 100

    static func search(_ query: String, in publication: Publication) async throws -> [PocketEPUBSearchHit] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        try Task.checkCancellation()
        let iterator = try await publication.search(query: query, options: .init(exact: true)).get()
        var hits: [PocketEPUBSearchHit] = []
        while hits.count < resultLimit {
            try Task.checkCancellation()
            guard let page = try await iterator.next().get() else { break }
            try Task.checkCancellation()
            for locator in page.locators.prefix(resultLimit - hits.count) {
                let context = [locator.text.before, locator.text.highlight, locator.text.after]
                    .compactMap { $0 }.joined()
                let snippet = context.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                hits.append(.init(id: hits.count, locator: locator, snippet: snippet.isEmpty ? query : snippet))
            }
        }
        return hits
    }
}
