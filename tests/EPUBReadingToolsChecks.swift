import Foundation
import ReadiumShared

@main
@MainActor
struct EPUBReadingToolsChecks {
    static func main() async throws {
        try checkBookmarkAndAnnotationRoundTripAndIsolation()
        try await checkSearchMatchesActualTextAtReadableLocations()
        print("EPUB bookmark, annotation and full-text search checks passed.")
    }

    private static func checkBookmarkAndAnnotationRoundTripAndIsolation() throws {
        let suite = "KomangaPocket.EPUBReadingToolsChecks.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite), let native = makeLocator() else {
            throw CheckFailure("Could not create the isolated reading tools fixture.")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = URL(string: "https://reader.example.test/komga")!
        let scope = PocketProgressScope(server: server, accountID: "first")
        let otherAccount = PocketProgressScope(server: server, accountID: "second")
        let otherServer = PocketProgressScope(server: URL(string: "https://other.example.test/komga")!, accountID: "first")
        let position = KomgaEPUBLocator(href: native.href.string, type: native.mediaType.string)
        let bookmark = PocketEPUBBookmark(locator: position, nativeLocator: native)
        let bookmarks = PocketEPUBBookmarkStore(scope: scope, bookID: "book", defaults: defaults)
        bookmarks.save([bookmark])

        let loaded = PocketEPUBBookmarkStore(scope: scope, bookID: "book", defaults: defaults).load()
        try expect(loaded.first?.id == bookmark.id && loaded.first?.nativeLocator == native && loaded.first?.locator.href == position.href,
                   "Bookmark did not restore its exact location.")
        try expect(PocketEPUBBookmarkStore(scope: otherAccount, bookID: "book", defaults: defaults).load().isEmpty,
                   "Bookmark leaked across accounts.")
        try expect(PocketEPUBBookmarkStore(scope: otherServer, bookID: "book", defaults: defaults).load().isEmpty,
                   "Bookmark leaked across servers.")
        try expect(PocketEPUBBookmarkStore(scope: scope, bookID: "other-book", defaults: defaults).load().isEmpty,
                   "Bookmark leaked across books.")

        guard var annotation = PocketEPUBAnnotation(locator: native) else { throw CheckFailure("Could not create the annotation.") }
        let annotations = PocketEPUBAnnotationStore(scope: scope, bookID: "book", defaults: defaults)
        annotations.save([annotation])
        try expect(annotations.load().count == 1 && annotations.load().first?.style == nil,
                   "An annotation without a stored style must still decode.")
        annotation.note = "回看这段插图的说明。"
        annotation.style = .underline
        annotations.save([annotation])
        let saved = PocketEPUBAnnotationStore(scope: scope, bookID: "book", defaults: defaults).load()
        try expect(saved.first?.id == annotation.id && saved.first?.locator == native &&
                   saved.first?.selectedText == "图书馆" && saved.first?.note == annotation.note && saved.first?.style == .underline,
                   "Annotation text, note, style or exact location did not round trip.")
        try expect(PocketEPUBAnnotationStore(scope: otherAccount, bookID: "book", defaults: defaults).load().isEmpty,
                   "Annotation leaked across accounts.")

        bookmarks.save([])
        try expect(bookmarks.load().isEmpty && annotations.load().first?.id == annotation.id,
                   "Deleting bookmarks interfered with annotations.")
        annotations.save([])
        try expect(annotations.load().isEmpty, "Deleting annotations failed.")
    }

    private static func checkSearchMatchesActualTextAtReadableLocations() async throws {
        let link = ReadiumShared.Link(href: "Text/chapter.xhtml", mediaType: .xhtml, title: "试读章节")
        let contents = """
        <html xmlns="http://www.w3.org/1999/xhtml" lang="zh"><body>
        <p>雨天的图书馆亮着灯。</p><p>翻过这一页，图书馆已经安静下来。</p>
        </body></html>
        """
        let publication = Publication(
            manifest: .init(readingOrder: [link]), container: FixtureContainer(contents: contents),
            servicesBuilder: .init(content: DefaultContentService.makeFactory(resourceContentIteratorFactories: [
                HTMLResourceContentIterator.Factory(),
            ]), search: ContentSearchService.makeFactory())
        )
        let hits = try await PocketEPUBTextSearch.search(" 图书馆 ", in: publication)
        try expect(hits.count == 2 && Set(hits.map(\.id)).count == 2, "Expected two distinct matches from the XHTML fixture.")
        try expect(hits.allSatisfy { $0.locator.href.string == link.href && $0.locator.text.highlight == "图书馆" },
                   "A search result lost its chapter or exact text locator.")
        try expect(hits.allSatisfy { $0.snippet.contains("图书馆") }, "A result snippet lost the query text.")
        let absent = try await PocketEPUBTextSearch.search("海边邮局", in: publication)
        try expect(absent.isEmpty, "Search reported matches for text outside the publication.")
    }

    private static func makeLocator() -> Locator? {
        guard let href = AnyURL(string: "Text/chapter.xhtml") else { return nil }
        return Locator(href: href, mediaType: .xhtml,
                       locations: .init(fragments: ["paragraph-1"], progression: 0.37),
                       text: .init(after: "亮着灯", before: "雨天的", highlight: "图书馆"))
    }

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw CheckFailure(description) }
    }

    private struct CheckFailure: LocalizedError {
        let errorDescription: String?

        init(_ description: String) { errorDescription = description }
    }

    private struct FixtureContainer: Container {
        let contents: String
        let sourceURL: AbsoluteURL? = nil
        var entries: Set<AnyURL> { Set([AnyURL(string: "Text/chapter.xhtml")].compactMap { $0 }) }

        subscript(url: any URLConvertible) -> (any Resource)? {
            url.anyURL.string == "Text/chapter.xhtml" ? DataResource(string: contents) : nil
        }
    }
}
