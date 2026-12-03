import Foundation

@main
struct ReadingModelChecks {
    @MainActor
    static func main() async {
        let suite = "KomangaPocket.ReadingModelChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let scope = PocketProgressScope(server: URL(string: "https://komga.example.test")!, accountID: "reader")
        let original = PocketServerProgress(page: 2, completed: false, readDate: "2026-12-03T06:00:00Z")
        let transport = ConnectionModel(scope: scope, remote: original)
        let chapter = makeChapter(original)
        let manga = PocketManga(id: "series", title: "Comic", author: "", summary: "", libraryName: "Fixture", cover: nil, featured: chapter)

        let initial = PocketReadingModel(store: PocketReadingStore(defaults: defaults))
        initial.activate(scope)
        transport.failReads = true
        initial.record(page: 7, completed: false, manga: manga, chapter: chapter, connection: transport)
        await initial.retryPending(connection: transport)
        precondition(transport.writes == 0)
        precondition(initial.records[chapter.id]?.needsSync == true)

        let reopened = PocketReadingModel(store: PocketReadingStore(defaults: defaults))
        reopened.activate(scope)
        precondition(reopened.chapterForReading(chapter).currentPage == 7)
        transport.failReads = false
        await reopened.retryPending(connection: transport)
        precondition(transport.writes == 1 && transport.remote?.page == 7)
        precondition(reopened.records[chapter.id]?.needsSync == false)

        let otherDevice = PocketServerProgress(page: 9, completed: false, readDate: "2026-12-03T06:03:00Z")
        transport.remote = otherDevice
        reopened.record(page: 6, completed: false, manga: manga, chapter: chapter, connection: transport)
        await reopened.retryPending(connection: transport)
        precondition(transport.writes == 1 && transport.remote == otherDevice)
        let conflict = reopened.conflict!
        precondition(conflict.record.page == 6 && conflict.remote?.page == 9)
        reopened.useServer(conflict)
        let currentChapter = makeChapter(otherDevice)
        precondition(reopened.chapterForReading(currentChapter).currentPage == 9)

        reopened.record(page: 12, completed: false, manga: manga, chapter: currentChapter, connection: transport)
        await reopened.retryPending(connection: transport)
        precondition(transport.writes == 1 && transport.remote?.completed == false)
        reopened.record(page: 12, completed: true, manga: manga, chapter: currentChapter, connection: transport)
        await reopened.retryPending(connection: transport)
        precondition(transport.writes == 2 && transport.remote?.completed == true)
        precondition(reopened.records[chapter.id]?.needsSync == false)

        let reread = makeChapter(transport.remote)
        reopened.record(page: 3, completed: false, manga: manga, chapter: reread, connection: transport)
        await reopened.retryPending(connection: transport)
        precondition(transport.writes == 2 && transport.remote?.completed == true)
        precondition(reopened.chapterForReading(reread).currentPage == 3)
        print("Reading model passed offline reopen, sync, remote conflict, explicit completion, and local rereading checks.")
    }

    private static func makeChapter(_ remote: PocketServerProgress?) -> PocketChapter {
        PocketChapter(
            id: "book", title: "Chapter", pageCount: 12, currentPage: remote?.page, isRead: remote?.completed == true,
            serverProgress: remote, hasServerProgressSnapshot: true
        )
    }
}

@MainActor
final class ConnectionModel {
    let progressScope: PocketProgressScope?
    var remote: PocketServerProgress?
    var failReads = false
    private(set) var writes = 0

    init(scope: PocketProgressScope, remote: PocketServerProgress?) {
        progressScope = scope
        self.remote = remote
    }

    func readProgress(bookID: String, scope: PocketProgressScope) async throws -> PocketServerProgress? {
        precondition(bookID == "book" && scope == progressScope)
        if failReads { throw URLError(.notConnectedToInternet) }
        return remote
    }

    func writeProgress(bookID: String, page: Int, completed: Bool, scope: PocketProgressScope) async throws {
        precondition(bookID == "book" && scope == progressScope)
        writes += 1
        remote = PocketServerProgress(page: page, completed: completed, readDate: "2026-12-03T06:0\(writes * 3 + 1):00Z")
    }
}
