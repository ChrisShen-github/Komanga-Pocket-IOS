import Foundation

struct PocketServerProgress: Codable, Hashable, Sendable {
    let page: Int
    let completed: Bool
    let readDate: String?
}

struct PocketProgressScope: Hashable, Codable, Sendable {
    let server: URL
    let accountID: String
}

enum PocketReadingSyncDecision: Equatable {
    case none
    case alreadySynced
    case write
    case conflict
}

struct PocketReadingRecord: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let mangaID: String
    let mangaTitle: String
    let chapterTitle: String
    let page: Int
    let pageCount: Int
    let completed: Bool
    let updated: Date
    let baseline: PocketServerProgress?
    let baselineKnown: Bool
    let needsSync: Bool
    var epubProgression: Double? = nil

    func syncDecision(for remote: PocketServerProgress?) -> PocketReadingSyncDecision {
        guard needsSync, page > 0, page <= pageCount else { return .none }

        // Writing the final page can complete the book on the server.
        guard completed || page < pageCount else { return .none }

        if let remote {
            if remote.page == page, remote.completed == completed {
                return .alreadySynced
            }
            if remote.completed && !completed {
                return .conflict
            }
        }

        // A nil remote represents a successful read of an absent record.
        if baselineKnown {
            return remote == baseline ? .write : .conflict
        }
        return remote == nil ? .write : .conflict
    }
}

@MainActor
final class PocketReadingStore {
    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func record(bookID: String, scope: PocketProgressScope) -> PocketReadingRecord? {
        guard let key = preferenceKey(for: scope) else { return nil }
        return entries(for: key)?[bookID]
    }

    func records(scope: PocketProgressScope) -> [PocketReadingRecord] {
        guard let key = preferenceKey(for: scope), let stored = entries(for: key) else {
            return []
        }
        return stored.values.sorted {
            if $0.updated == $1.updated { return $0.id < $1.id }
            return $0.updated > $1.updated
        }
    }

    func save(_ record: PocketReadingRecord, scope: PocketProgressScope) {
        guard let key = preferenceKey(for: scope), var stored = entries(for: key) else {
            return
        }
        stored[record.id] = record
        write(stored, for: key)
    }

    func remove(bookID: String, scope: PocketProgressScope) {
        guard let key = preferenceKey(for: scope), var stored = entries(for: key),
              stored.removeValue(forKey: bookID) != nil else {
            return
        }
        write(stored, for: key)
    }

    func markReadingDay(in scope: PocketProgressScope, now: Date = .now) {
        guard let key = preferenceKey(for: scope) else { return }
        let day = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let value = "\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)"
        let activityKey = key + ".days"
        var days = defaults.stringArray(forKey: activityKey) ?? []
        if !days.contains(value) {
            days.append(value)
            defaults.set(days, forKey: activityKey)
        }
    }

    func readingDays(in scope: PocketProgressScope) -> Int {
        guard let key = preferenceKey(for: scope) else { return 0 }
        return defaults.stringArray(forKey: key + ".days")?.count ?? 0
    }

    func clear(scope: PocketProgressScope) {
        guard let key = preferenceKey(for: scope) else { return }
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: key + ".days")
    }

    private func preferenceKey(for scope: PocketProgressScope) -> String? {
        guard let address = URLComponents(url: scope.server, resolvingAgainstBaseURL: true),
              let host = address.host, !host.isEmpty, !scope.accountID.isEmpty,
              address.user == nil, address.password == nil,
              address.query == nil, address.fragment == nil else {
            return nil
        }
        let server = Data(scope.server.absoluteString.utf8).base64EncodedString()
        let account = Data(scope.accountID.utf8).base64EncodedString()
        return "komanga.reading.v1.\(server).\(account)"
    }

    private func entries(for key: String) -> [String: PocketReadingRecord]? {
        guard let stored = defaults.object(forKey: key) else { return [:] }
        guard let data = stored as? Data else { return nil }
        return try? decoder.decode([String: PocketReadingRecord].self, from: data)
    }

    private func write(_ stored: [String: PocketReadingRecord], for key: String) {
        if stored.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? encoder.encode(stored) {
            defaults.set(data, forKey: key)
        }
    }
}
