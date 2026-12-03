import Foundation

@main
struct ReadingProgressChecks {
    @MainActor
    static func main() {
        let firstRead = PocketServerProgress(page: 6, completed: false, readDate: "first")
        let laterRead = PocketServerProgress(page: 6, completed: false, readDate: "later")

        let noBaseline = makeRecord()
        precondition(noBaseline.syncDecision(for: nil) == .write)
        precondition(noBaseline.syncDecision(for: firstRead) == .conflict)

        let knownAbsent = makeRecord(baselineKnown: true)
        precondition(knownAbsent.syncDecision(for: nil) == .write)
        precondition(knownAbsent.syncDecision(for: firstRead) == .conflict)

        let earlierPage = makeRecord(page: 3, baseline: firstRead, baselineKnown: true)
        precondition(earlierPage.syncDecision(for: firstRead) == .write)
        precondition(earlierPage.syncDecision(for: laterRead) == .conflict)
        precondition(earlierPage.syncDecision(for: nil) == .conflict)
        let samePage = PocketServerProgress(page: 3, completed: false, readDate: "later")
        precondition(earlierPage.syncDecision(for: samePage) == .alreadySynced)

        let remoteDone = PocketServerProgress(page: 12, completed: true, readDate: "first")
        let reread = makeRecord(page: 3, baseline: remoteDone, baselineKnown: true)
        precondition(reread.syncDecision(for: remoteDone) == .conflict)

        let lastPage = makeRecord(page: 12, baseline: firstRead, baselineKnown: true)
        precondition(lastPage.syncDecision(for: firstRead) == .none)
        let finished = makeRecord(page: 12, completed: true, baseline: firstRead, baselineKnown: true)
        precondition(finished.syncDecision(for: firstRead) == .write)
        precondition(finished.syncDecision(for: remoteDone) == .alreadySynced)
        precondition(makeRecord(needsSync: false).syncDecision(for: firstRead) == .none)

        let suiteName = "KomangaPocket.ReadingProgressChecks.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName),
              let firstURL = URL(string: "https://komga.example.test/library-a"),
              let secondURL = URL(string: "https://komga.example.test/library-b") else {
            fatalError("Could not initialize reading-progress fixtures.")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PocketReadingStore(defaults: defaults)
        let scope = PocketProgressScope(server: firstURL, accountID: "one")
        let otherAccount = PocketProgressScope(server: firstURL, accountID: "two")
        let otherServer = PocketProgressScope(server: secondURL, accountID: "one")
        store.save(earlierPage, scope: scope)

        let reopened = PocketReadingStore(defaults: defaults)
        precondition(reopened.record(bookID: earlierPage.id, scope: scope) == earlierPage)
        precondition(reopened.records(scope: otherAccount).isEmpty)
        precondition(reopened.records(scope: otherServer).isEmpty)

        let newer = makeRecord(id: "book-two", updated: Date(timeIntervalSince1970: 120))
        reopened.save(newer, scope: scope)
        precondition(store.records(scope: scope) == [newer, earlierPage])

        store.remove(bookID: newer.id, scope: scope)
        precondition(reopened.records(scope: scope) == [earlierPage])
        print("Reading-progress checks passed.")
    }

    private static func makeRecord(
        id: String = "book-one",
        page: Int = 4,
        completed: Bool = false,
        updated: Date = Date(timeIntervalSince1970: 60),
        baseline: PocketServerProgress? = nil,
        baselineKnown: Bool = false,
        needsSync: Bool = true
    ) -> PocketReadingRecord {
        PocketReadingRecord(
            id: id, mangaID: "manga", mangaTitle: "Manga", chapterTitle: "Chapter",
            page: page, pageCount: 12, completed: completed, updated: updated,
            baseline: baseline, baselineKnown: baselineKnown, needsSync: needsSync
        )
    }
}
