import Foundation
import Observation

@MainActor
@Observable
final class PocketBookmarks {
    private var pagesByChapter: [String: Set<Int>] = [:]
    private var scope: PocketProgressScope?

    func activate(_ scope: PocketProgressScope?) {
        self.scope = scope
        guard let scope, let data = UserDefaults.standard.data(forKey: Self.key(scope)) else {
            pagesByChapter = [:]
            return
        }
        pagesByChapter = (try? JSONDecoder().decode([String: Set<Int>].self, from: data)) ?? [:]
    }

    func pages(in chapter: String) -> [Int] { (pagesByChapter[chapter] ?? []).sorted() }

    func contains(_ page: Int, in chapter: String) -> Bool { pagesByChapter[chapter]?.contains(page) == true }

    func toggle(_ page: Int, in chapter: String) {
        guard let scope, page > 0 else { return }
        var pages = pagesByChapter[chapter] ?? []
        if !pages.insert(page).inserted { pages.remove(page) }
        pagesByChapter[chapter] = pages.isEmpty ? nil : pages
        if let data = try? JSONEncoder().encode(pagesByChapter) {
            UserDefaults.standard.set(data, forKey: Self.key(scope))
        }
    }

    static func removeAccount(_ scope: PocketProgressScope) {
        UserDefaults.standard.removeObject(forKey: key(scope))
    }

    private static func key(_ scope: PocketProgressScope) -> String {
        let address = Data(scope.server.absoluteString.utf8).base64EncodedString()
        let account = Data(scope.accountID.utf8).base64EncodedString()
        return "komanga.bookmarks.v1.\(address).\(account)"
    }
}
