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
        transport.canSyncProgress = false
        initial.record(page: 7, completed: false, manga: manga, chapter: chapter, connection: transport)
        await initial.retryPending(connection: transport)
        precondition(transport.readTimes.isEmpty)
        precondition(initial.syncStatus(bookID: chapter.id, canReachServer: false) != nil)
        transport.canSyncProgress = true
        transport.failReads = true
        await initial.retryPending(connection: transport)
        precondition(transport.writes == 0)
        precondition(initial.records[chapter.id]?.needsSync == true)
        precondition(initial.syncStatus(bookID: chapter.id) != nil)

        let reopened = PocketReadingModel(store: PocketReadingStore(defaults: defaults))
        reopened.activate(scope)
        precondition(reopened.chapterForReading(chapter).currentPage == 7)
        transport.failReads = false
        await reopened.retryPending(connection: transport)
        precondition(transport.writes == 1 && transport.remote?.page == 7)
        precondition(reopened.records[chapter.id]?.needsSync == false)
        precondition(reopened.syncStatus(bookID: chapter.id) == nil)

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
        await checkCadence(defaults: defaults, original: original)
        await checkFlushDuringWrite(defaults: defaults, original: original)
        await checkEPUBHistory(defaults: defaults, original: original)
        print("Reading model passed offline reopen, sync, remote conflict, explicit completion, and local rereading checks.")
        print("Reading cadence checks passed for continuous page changes, local persistence, quiet sync, and immediate exit flush.")
    }

    @MainActor
    private static func checkEPUBHistory(defaults: UserDefaults, original: PocketServerProgress) async {
        let (scope, transport, chapter, manga) = makeFixture(account: "epub-history", remote: original)
        let store = PocketReadingStore(defaults: defaults)
        let model = PocketReadingModel(store: store)
        model.activate(scope)
        var textEPUB = chapter
        textEPUB.isEPUB = true
        textEPUB.epubDivinaCompatible = false
        precondition(textEPUB.isReadable && textEPUB.usesEPUBReader && !textEPUB.usesImagePages)

        var imageEPUB = textEPUB
        imageEPUB.epubDivinaCompatible = true
        let updatedImage = imageEPUB.showing(page: 2)
        precondition(updatedImage.usesImagePages && !updatedImage.usesEPUBReader)

        model.recordEPUBProgress(0.42, manga: manga, chapter: textEPUB, in: scope)
        model.recordEPUBProgress(.nan, manga: manga, chapter: textEPUB, in: scope)
        model.flush(bookID: textEPUB.id, connection: transport)
        await model.retryPending(connection: transport)
        precondition(transport.readTimes.isEmpty && transport.writes == 0)
        precondition(model.presenting(textEPUB).epubProgression == 0.42)

        let reopened = PocketReadingModel(store: store)
        reopened.activate(scope)
        precondition(reopened.records[chapter.id]?.epubProgression == 0.42)
        let other = PocketProgressScope(server: scope.server, accountID: "other-reader")
        reopened.activate(other)
        precondition(reopened.records[chapter.id] == nil)
    }

    @MainActor
    private static func checkCadence(defaults: UserDefaults, original: PocketServerProgress) async {
        let (scope, transport, chapter, manga) = makeFixture(account: "cadence", remote: original)
        let store = PocketReadingStore(defaults: defaults)
        let interval = Duration.milliseconds(240)
        let model = PocketReadingModel(store: store, syncInterval: interval)
        model.activate(scope)

        let started = ContinuousClock.now
        var page = 3
        model.record(page: page, completed: false, manga: manga, chapter: chapter, connection: transport)
        precondition(store.record(bookID: chapter.id, scope: scope)?.page == page)
        precondition(transport.readTimes.isEmpty && model.syncStatus(bookID: chapter.id) == nil)

        // Keep turning pages until the first round starts so a trailing-only delay cannot pass.
        let turnOnce = Duration.milliseconds(30)
        let deadline = started.advanced(by: .seconds(2))
        while transport.writes == 0 && ContinuousClock.now < deadline {
            page = page == 10 ? 3 : page + 1
            model.record(page: page, completed: false, manga: manga, chapter: chapter, connection: transport)
            try? await Task.sleep(for: turnOnce)
        }
        precondition(transport.writtenPages == [page])
        precondition(started.duration(to: transport.readTimes[0]) >= interval)

        model.record(page: 11, completed: false, manga: manga, chapter: chapter, connection: transport)
        precondition(store.record(bookID: chapter.id, scope: scope)?.page == 11)
        precondition(transport.writtenPages == [page])
        await waitFor { transport.writes == 2 }
        precondition(transport.writtenPages == [page, 11])
        precondition(transport.readTimes[0].duration(to: transport.readTimes[2]) >= interval)
        try? await Task.sleep(for: interval)
        precondition(transport.readTimes.count == 4, "A synced record must stay idle.")
    }

    @MainActor
    private static func checkFlushDuringWrite(defaults: UserDefaults, original: PocketServerProgress) async {
        let (scope, transport, chapter, manga) = makeFixture(account: "flush", remote: original)
        let model = PocketReadingModel(store: PocketReadingStore(defaults: defaults), syncInterval: .seconds(15))
        model.activate(scope)
        transport.pauseNextWrite = true
        model.record(page: 4, completed: false, manga: manga, chapter: chapter, connection: transport)
        model.flush(bookID: chapter.id, connection: transport)
        await waitFor { transport.hasPausedWrite }
        precondition(model.syncStatus(bookID: chapter.id) == nil)

        model.record(page: 5, completed: false, manga: manga, chapter: chapter, connection: transport)
        model.record(page: 6, completed: false, manga: manga, chapter: chapter, connection: transport)
        model.flush(bookID: chapter.id, connection: transport)
        precondition(transport.writes == 0)
        transport.resumeWrite()
        await waitFor { transport.writes == 2 && model.records[chapter.id]?.needsSync == false }
        precondition(transport.writtenPages == [4, 6])
    }

    @MainActor
    private static func makeFixture(account: String, remote: PocketServerProgress) -> (
        PocketProgressScope, ConnectionModel, PocketChapter, PocketManga
    ) {
        let scope = PocketProgressScope(server: URL(string: "https://komga.example.test")!, accountID: account)
        let chapter = makeChapter(remote)
        let manga = PocketManga(id: "series", title: "Comic", author: "", summary: "", libraryName: "Fixture", cover: nil, featured: chapter)
        return (scope, ConnectionModel(scope: scope, remote: remote), chapter, manga)
    }

    @MainActor
    private static func waitFor(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        precondition(condition(), "Expected reading sync activity did not complete.")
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
    var canSyncProgress = true
    var failReads = false
    var pauseNextWrite = false
    private var pausedWrite: CheckedContinuation<Void, Never>?
    private(set) var readTimes: [ContinuousClock.Instant] = []
    private(set) var writtenPages: [Int] = []

    var writes: Int { writtenPages.count }
    var hasPausedWrite: Bool { pausedWrite != nil }

    init(scope: PocketProgressScope, remote: PocketServerProgress?) {
        progressScope = scope
        self.remote = remote
    }

    func readProgress(bookID: String, scope: PocketProgressScope) async throws -> PocketServerProgress? {
        precondition(bookID == "book" && scope == progressScope)
        readTimes.append(.now)
        if failReads { throw URLError(.notConnectedToInternet) }
        return remote
    }

    func writeProgress(bookID: String, page: Int, completed: Bool, scope: PocketProgressScope) async throws {
        precondition(bookID == "book" && scope == progressScope)
        if pauseNextWrite {
            pauseNextWrite = false
            await withCheckedContinuation { pausedWrite = $0 }
        }
        writtenPages.append(page)
        let date = String(format: "2026-12-03T06:%02d:00Z", writes * 3 + 1)
        remote = PocketServerProgress(page: page, completed: completed, readDate: date)
    }

    func resumeWrite() {
        let continuation = pausedWrite
        pausedWrite = nil
        continuation?.resume()
    }
}
