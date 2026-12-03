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
    @ObservationIgnored private var scheduled: [String: Task<Void, Never>] = [:]
    private(set) var records: [String: PocketReadingRecord] = [:]
    private(set) var conflict: Conflict?
    private(set) var syncing: Set<String> = []
    private var scope: PocketProgressScope?

    init(store: PocketReadingStore = PocketReadingStore()) {
        self.store = store
    }

    var recent: [PocketReadingRecord] {
        records.values.sorted {
            $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated
        }
    }

    func activate(_ scope: PocketProgressScope?) {
        guard self.scope != scope else { return }
        for task in scheduled.values { task.cancel() }
        scheduled.removeAll()
        syncing.removeAll()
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
        guard let local = records[chapter.id], chapter.pageCount > 0, (1...chapter.pageCount).contains(local.page),
              !prefersServer(chapter.serverProgress, over: local) else { return chapter }
        return chapter.showing(page: local.page, isRead: chapter.isRead || local.completed)
    }

    func record(
        page: Int,
        completed: Bool,
        manga: PocketManga,
        chapter: PocketChapter,
        connection: ConnectionModel
    ) {
        guard scope != nil, chapter.pageCount > 0, (1...chapter.pageCount).contains(page) else { return }
        let previous = records[chapter.id]
        let isComplete = completed && page == chapter.pageCount
        if previous?.page == page, previous?.completed == isComplete { return }
        if previous?.completed == true, !isComplete, previous?.needsSync == true || !chapter.isRead { return }

        let preference = previous.map { prefersServer(chapter.serverProgress, over: $0) } ?? true
        let keepBaseline = !preference && previous?.baselineKnown == true
        let baseline = keepBaseline ? previous?.baseline : chapter.serverProgress
        let baselineKnown = keepBaseline || chapter.hasServerProgressSnapshot
        let isRereading = !isComplete && (chapter.isRead || baseline?.completed == true)
        let record = PocketReadingRecord(
            id: chapter.id, mangaID: manga.id, mangaTitle: manga.title, chapterTitle: chapter.title,
            page: page, pageCount: chapter.pageCount, completed: isComplete, updated: .now,
            baseline: baseline, baselineKnown: baselineKnown, needsSync: !isRereading
        )
        save(record)
        if canSync(record) { schedule(bookID: record.id, connection: connection, now: isComplete) }
    }

    func flush(bookID: String, connection: ConnectionModel) {
        guard let record = records[bookID], canSync(record) else { return }
        schedule(bookID: bookID, connection: connection, now: true)
    }

    func retryPending(connection: ConnectionModel) async {
        for record in recent where canSync(record) {
            if Task.isCancelled || conflict != nil { return }
            await sync(bookID: record.id, connection: connection)
        }
    }

    func syncStatus(bookID: String) -> String? {
        if conflict?.id == bookID { return "阅读位置不同" }
        if syncing.contains(bookID) { return "正在同步阅读进度" }
        guard let record = records[bookID] else { return nil }
        if canSync(record) { return "已存到本机，等待同步" }
        if record.needsSync || (!record.completed && record.baseline?.completed == true) {
            return "阅读位置已存在本机"
        }
        return nil
    }

    func keepLocal(_ choice: Conflict, connection: ConnectionModel) {
        guard conflict?.id == choice.id, let latest = records[choice.id] else { return }
        conflict = nil
        let canUpdateServer = choice.remote?.completed != true || latest.completed
        save(latest.based(on: choice.remote, needsSync: canUpdateServer))
        flush(bookID: latest.id, connection: connection)
    }

    func useServer(_ choice: Conflict) {
        guard conflict?.id == choice.id, let latest = records[choice.id] else { return }
        conflict = nil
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
        guard !local.needsSync, let remote, let candidate = Self.date(remote.readDate),
              let saved = Self.date(local.baseline?.readDate) else { return false }
        return candidate > saved
    }

    private static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private func schedule(bookID: String, connection: ConnectionModel, now: Bool) {
        scheduled[bookID]?.cancel()
        scheduled[bookID] = Task { [weak self] in
            if !now { try? await Task.sleep(for: .milliseconds(650)) }
            guard !Task.isCancelled, let self else { return }
            self.scheduled[bookID] = nil
            await self.sync(bookID: bookID, connection: connection)
        }
    }

    private func sync(bookID: String, connection: ConnectionModel) async {
        guard let scope, scope == connection.progressScope, conflict == nil,
              syncing.insert(bookID).inserted else { return }
        defer { if self.scope == scope { syncing.remove(bookID) } }

        while let candidate = records[bookID], canSync(candidate), !Task.isCancelled, self.scope == scope {
            do {
                let remote = try await connection.readProgress(bookID: bookID, scope: scope)
                guard self.scope == scope else { return }
                guard records[bookID] == candidate else { continue }

                switch candidate.syncDecision(for: remote) {
                case .none:
                    return
                case .alreadySynced:
                    save(candidate.based(on: remote, needsSync: false))
                case .conflict:
                    if conflict == nil { conflict = Conflict(record: candidate, remote: remote) }
                    return
                case .write:
                    try await connection.writeProgress(
                        bookID: bookID, page: candidate.page, completed: candidate.completed, scope: scope
                    )
                    let receipt = try await connection.readProgress(bookID: bookID, scope: scope)
                    guard self.scope == scope, let latest = records[bookID] else { return }
                    guard let receipt, receipt.page == candidate.page, receipt.completed == candidate.completed else {
                        if conflict == nil { conflict = Conflict(record: latest, remote: receipt) }
                        return
                    }
                    let changed = latest.page != candidate.page || latest.completed != candidate.completed
                    save(latest.based(on: receipt, needsSync: changed && latest.needsSync))
                }
            } catch {
                // The durable record is available on the next foreground retry even if HTTP failed or the app left the screen.
                return
            }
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
        store.remove(bookID: bookID, scope: scope)
        records.removeValue(forKey: bookID)
    }
}

private extension PocketReadingRecord {
    func based(on snapshot: PocketServerProgress?, needsSync: Bool) -> PocketReadingRecord {
        PocketReadingRecord(
            id: id, mangaID: mangaID, mangaTitle: mangaTitle, chapterTitle: chapterTitle,
            page: page, pageCount: pageCount, completed: completed, updated: updated,
            baseline: snapshot, baselineKnown: true, needsSync: needsSync
        )
    }
}
