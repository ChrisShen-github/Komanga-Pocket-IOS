import Foundation
import Observation

@MainActor
@Observable
final class PocketReadingModel {
    struct Conflict: Identifiable, Equatable {
        let record: PocketReadingRecord
        let remote: PocketServerProgress?

        var id: String { record.id }
    }

    private let store: PocketReadingStore
    private let syncInterval: Duration
    @ObservationIgnored private var scheduled: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var flushAfterFlight: Set<String> = []
    @ObservationIgnored private var activation = UUID()
    private(set) var records: [String: PocketReadingRecord] = [:]
    private(set) var conflict: Conflict?
    private var failed: Set<String> = []
    private var scope: PocketProgressScope?

    init(store: PocketReadingStore = PocketReadingStore(), syncInterval: Duration = .seconds(15)) {
        self.store = store
        self.syncInterval = syncInterval
    }

    var recent: [PocketReadingRecord] {
        records.values.sorted {
            $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated
        }
    }

    func activate(_ scope: PocketProgressScope?) {
        guard self.scope != scope else { return }
        activation = UUID()
        for task in scheduled.values { task.cancel() }
        scheduled.removeAll()
        inFlight.removeAll()
        flushAfterFlight.removeAll()
        failed.removeAll()
        conflict = nil
        self.scope = scope
        let saved = scope.map { store.records(scope: $0) } ?? []
        records = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func chapterForReading(_ chapter: PocketChapter) -> PocketChapter {
        let presented = presenting(chapter)
        guard presented.isRead else { return presented }
        if let local = records[chapter.id], !local.completed, !prefersServer(chapter.serverProgress, over: local) {
            return presented
        }
        return presented.showing(page: nil)
    }

    func presenting(_ chapter: PocketChapter) -> PocketChapter {
        guard let local = records[chapter.id], !prefersServer(chapter.serverProgress, over: local) else { return chapter }
        if chapter.usesEPUBReader, let progression = local.epubProgression {
            var presented = chapter.showing(page: chapter.currentPage, isRead: chapter.isRead || local.completed)
            presented.epubProgression = progression
            return presented
        }
        guard chapter.usesImagePages, (1...chapter.pageCount).contains(local.page) else { return chapter }
        return chapter.showing(page: local.page, isRead: chapter.isRead || local.completed)
    }

    func recordEPUBProgress(_ fraction: Double, manga: PocketManga, chapter: PocketChapter, in scope: PocketProgressScope) {
        guard self.scope == scope, chapter.usesEPUBReader, fraction.isFinite, (0...1).contains(fraction) else { return }
        let previous = records[chapter.id]
        let completed = chapter.isRead || previous?.completed == true || fraction == 1
        if previous?.epubProgression == fraction, previous?.completed == completed { return }
        save(PocketReadingRecord(
            id: chapter.id, mangaID: manga.id, mangaTitle: manga.title, chapterTitle: chapter.title,
            page: 0, pageCount: chapter.pageCount, completed: completed, updated: .now,
            baseline: nil, baselineKnown: false, needsSync: false, epubProgression: fraction
        ))
        store.markReadingDay(in: scope)
    }

    func record(
        page: Int,
        completed: Bool,
        manga: PocketManga,
        chapter: PocketChapter,
        connection: ConnectionModel
    ) {
        guard let scope, scope == connection.progressScope,
              chapter.pageCount > 0, (1...chapter.pageCount).contains(page) else { return }
        let previous = records[chapter.id]
        let isComplete = completed && page == chapter.pageCount
        if previous?.page == page, previous?.completed == isComplete { return }
        if previous?.completed == true, !isComplete, previous?.needsSync == true || !chapter.isRead { return }

        let preference = previous.map { prefersServer(chapter.serverProgress, over: $0) } ?? true
        let keepBaseline = !preference && previous?.baselineKnown == true
        let baseline = keepBaseline ? previous?.baseline : chapter.serverProgress
        let baselineKnown = keepBaseline || chapter.hasServerProgressSnapshot
        let isRereading = !isComplete && (chapter.isRead || baseline?.completed == true)
        let alreadyAtBaseline = baselineKnown && baseline?.page == page && baseline?.completed == isComplete
            && previous?.needsSync != true && !inFlight.contains(chapter.id)
        let record = PocketReadingRecord(
            id: chapter.id, mangaID: manga.id, mangaTitle: manga.title, chapterTitle: chapter.title,
            page: page, pageCount: chapter.pageCount, completed: isComplete, updated: .now,
            baseline: baseline, baselineKnown: baselineKnown, needsSync: !isRereading && !alreadyAtBaseline
        )
        save(record)
        if canSync(record) { schedule(bookID: record.id, connection: connection, now: isComplete) }
    }

    func flush(bookID: String, connection: ConnectionModel) {
        guard let record = records[bookID], canSync(record) else { return }
        schedule(bookID: bookID, connection: connection, now: true)
    }

    func retryPending(connection: ConnectionModel) async {
        let activation = self.activation
        for record in recent where canSync(record) {
            guard !Task.isCancelled, self.activation == activation, connection.canSyncProgress,
                  conflict == nil else { return }
            if inFlight.contains(record.id) {
                flushAfterFlight.insert(record.id)
                continue
            }
            scheduled.removeValue(forKey: record.id)?.cancel()
            // Finish a started round across scene changes so a successful PATCH can be confirmed.
            let round = Task(priority: .utility) {
                guard self.activation == activation else { return }
                await self.sync(bookID: record.id, connection: connection)
            }
            await round.value
        }
    }

    func syncStatus(bookID: String, canReachServer: Bool = true) -> String? {
        if conflict?.id == bookID { return "阅读位置不同" }
        guard let record = records[bookID], canSync(record),
              !canReachServer || failed.contains(bookID) else { return nil }
        return "已存到本机，等待同步"
    }

    func keepLocal(_ choice: Conflict, connection: ConnectionModel) {
        guard conflict?.id == choice.id, let latest = records[choice.id] else { return }
        conflict = nil
        failed.remove(choice.id)
        let canUpdateServer = choice.remote?.completed != true || latest.completed
        save(latest.based(on: choice.remote, needsSync: canUpdateServer))
        flush(bookID: latest.id, connection: connection)
    }

    func useServer(_ choice: Conflict) {
        guard conflict?.id == choice.id, let latest = records[choice.id] else { return }
        conflict = nil
        failed.remove(choice.id)
        guard let remote = choice.remote, (1...max(1, latest.pageCount)).contains(remote.page) else {
            forget(bookID: latest.id)
            return
        }
        save(PocketReadingRecord(
            id: latest.id, mangaID: latest.mangaID, mangaTitle: latest.mangaTitle, chapterTitle: latest.chapterTitle,
            page: remote.page, pageCount: latest.pageCount, completed: remote.completed, updated: .now,
            baseline: remote, baselineKnown: true, needsSync: false
        ))
    }

    func deferConflict() { conflict = nil }

    func prefersServer(_ remote: PocketServerProgress?, over local: PocketReadingRecord) -> Bool {
        guard !local.needsSync, let remote, let candidate = Self.date(remote.readDate) else { return false }
        if local.epubProgression != nil { return candidate > local.updated }
        guard let saved = Self.date(local.baseline?.readDate) else { return false }
        return candidate > saved
    }

    private static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private func schedule(bookID: String, connection: ConnectionModel, now: Bool) {
        guard conflict == nil, connection.canSyncProgress, let record = records[bookID], canSync(record) else { return }
        if inFlight.contains(bookID) {
            if now { flushAfterFlight.insert(bookID) }
            return
        }
        if scheduled[bookID] != nil && !now { return }
        scheduled.removeValue(forKey: bookID)?.cancel()
        let activation = self.activation
        let interval = failed.contains(bookID) ? max(syncInterval, .seconds(30)) : syncInterval
        scheduled[bookID] = Task(priority: .utility) { [weak self] in
            if !now { try? await Task.sleep(for: interval) }
            guard !Task.isCancelled, let self, self.activation == activation else { return }
            self.scheduled[bookID] = nil
            await self.sync(bookID: bookID, connection: connection)
        }
    }

    private func sync(bookID: String, connection: ConnectionModel) async {
        guard !Task.isCancelled, let scope, scope == connection.progressScope, connection.canSyncProgress,
              conflict == nil, let initial = records[bookID], canSync(initial), inFlight.insert(bookID).inserted else { return }
        let activation = self.activation
        var newerPageNeedsSync = false
        defer {
            if self.activation == activation {
                inFlight.remove(bookID)
                let flush = flushAfterFlight.remove(bookID) != nil
                if flush || newerPageNeedsSync {
                    schedule(bookID: bookID, connection: connection, now: flush && !failed.contains(bookID))
                }
            }
        }

        do {
            let remote = try await connection.readProgress(bookID: bookID, scope: scope)
            guard !Task.isCancelled, self.activation == activation, scope == connection.progressScope, conflict == nil,
                  let candidate = records[bookID], canSync(candidate) else { return }

            switch candidate.syncDecision(for: remote) {
            case .none:
                return
            case .alreadySynced:
                save(candidate.based(on: remote, needsSync: false))
            case .conflict:
                if conflict == nil { conflict = Conflict(record: candidate, remote: remote) }
                return
            case .write:
                try await connection.writeProgress(bookID: bookID, page: candidate.page, completed: candidate.completed, scope: scope)
                guard !Task.isCancelled, self.activation == activation, scope == connection.progressScope else { return }
                let receipt = try await connection.readProgress(bookID: bookID, scope: scope)
                guard !Task.isCancelled, self.activation == activation, scope == connection.progressScope,
                      let latest = records[bookID] else { return }
                guard let receipt, receipt.page == candidate.page, receipt.completed == candidate.completed else {
                    if conflict == nil { conflict = Conflict(record: latest, remote: receipt) }
                    return
                }
                let changed = latest.page != candidate.page || latest.completed != candidate.completed
                newerPageNeedsSync = changed && latest.needsSync
                save(latest.based(on: receipt, needsSync: newerPageNeedsSync))
            }
            failed.remove(bookID)
        } catch is CancellationError {
            return
        } catch {
            guard self.activation == activation else { return }
            failed.insert(bookID)
            newerPageNeedsSync = records[bookID] != initial
        }
    }

    private func canSync(_ record: PocketReadingRecord) -> Bool {
        record.needsSync && (record.completed || record.page < record.pageCount)
    }

    private func save(_ record: PocketReadingRecord) {
        guard let scope else { return }
        store.save(record, scope: scope)
        records[record.id] = record
    }

    private func forget(bookID: String) {
        guard let scope else { return }
        scheduled.removeValue(forKey: bookID)?.cancel()
        failed.remove(bookID)
        store.remove(bookID: bookID, scope: scope)
        records.removeValue(forKey: bookID)
    }
}

private extension PocketReadingRecord {
    func based(on snapshot: PocketServerProgress?, needsSync: Bool) -> PocketReadingRecord {
        PocketReadingRecord(
            id: id, mangaID: mangaID, mangaTitle: mangaTitle, chapterTitle: chapterTitle,
            page: page, pageCount: pageCount, completed: completed, updated: updated,
            baseline: snapshot, baselineKnown: true, needsSync: needsSync, epubProgression: epubProgression
        )
    }
}
