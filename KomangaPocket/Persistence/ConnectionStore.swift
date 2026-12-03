import Foundation
import Security

@MainActor
struct ConnectionStore {
    private struct Record: Codable {
        var server: SavedKomgaServer
        let credentialID: String
    }

    private struct LegacyRecord: Decodable {
        let profile: ServerProfile
        let credentialID: String
    }

    private struct Vault: Codable {
        var activeID: UUID?
        var records: [Record] = []
    }

    private static let vaultKey = "komga.connections.v2"
    private static let legacyKey = "komga.activeConnection"
    private static let service = (Bundle.main.bundleIdentifier ?? "org.komangapocket.reader") + ".komga"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var lastAddress: String? {
        (try? savedServers().first)?.profile.baseURL.absoluteString
    }

    func savedServers() throws -> [SavedKomgaServer] {
        try vault().records.map(\.server)
    }

    func load() throws -> (SavedKomgaServer, ServerCredentials)? {
        let current = try vault()
        guard let record = current.records.first(where: { $0.server.id == current.activeID }) else { return nil }
        return (record.server, try credentials(for: record))
    }

    func select(_ id: UUID) throws -> (SavedKomgaServer, ServerCredentials) {
        var current = try vault()
        guard let record = current.records.first(where: { $0.server.id == id }) else { throw StoreError.read }
        let credentials = try credentials(for: record)
        current.activeID = id
        persist(try encode(current))
        return (record.server, credentials)
    }

    private func credentials(for record: Record) throws -> ServerCredentials {

        var query = keychainQuery(for: record.credentialID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            throw StoreError.read
        }

        do {
            return try JSONDecoder().decode(ServerCredentials.self, from: data)
        } catch {
            throw StoreError.read
        }
    }

    func save(profile: ServerProfile, credentials: ServerCredentials) throws -> SavedKomgaServer {
        var current = try vault()
        let existing = current.records.firstIndex {
            $0.server.profile.baseURL == profile.baseURL && $0.server.profile.account.id == profile.account.id
        }
        let previous = existing.map { current.records[$0] }
        let server = SavedKomgaServer(id: previous?.server.id ?? UUID(), name: previous?.server.name ?? "", profile: profile)
        let record = Record(server: server, credentialID: UUID().uuidString)
        if let existing { current.records[existing] = record } else { current.records.insert(record, at: 0) }
        current.activeID = server.id
        let updatedVault = try encode(current)
        let credentialData: Data
        do {
            credentialData = try JSONEncoder().encode(credentials)
        } catch {
            throw StoreError.write
        }

        var attributes = keychainQuery(for: record.credentialID)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = credentialData
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw StoreError.write
        }

        persist(updatedVault)
        if let previous {
            try? removeCredentials(for: previous.credentialID)
        }
        return server
    }

    func rename(_ id: UUID, to name: String) throws {
        var current = try vault()
        guard let index = current.records.firstIndex(where: { $0.server.id == id }) else { throw StoreError.read }
        current.records[index].server.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        persist(try encode(current))
    }

    func remove(_ id: UUID) throws {
        var current = try vault()
        guard let index = current.records.firstIndex(where: { $0.server.id == id }) else { return }
        let record = current.records.remove(at: index)
        if current.activeID == id { current.activeID = current.records.first?.server.id }
        let updated = try encode(current)
        try removeCredentials(for: record.credentialID)
        persist(updated)
    }

    private func vault() throws -> Vault {
        do {
            if let data = defaults.data(forKey: Self.vaultKey) {
                return try JSONDecoder().decode(Vault.self, from: data)
            }
            guard let legacy = defaults.data(forKey: Self.legacyKey) else { return Vault() }
            let record = try JSONDecoder().decode(LegacyRecord.self, from: legacy)
            let id = UUID(uuidString: record.credentialID) ?? UUID()
            let server = SavedKomgaServer(id: id, name: "", profile: record.profile)
            let migrated = Vault(activeID: id, records: [Record(server: server, credentialID: record.credentialID)])
            persist(try encode(migrated))
            return migrated
        } catch {
            throw StoreError.read
        }
    }

    private func encode(_ vault: Vault) throws -> Data {
        do { return try JSONEncoder().encode(vault) }
        catch { throw StoreError.write }
    }

    private func persist(_ data: Data) {
        defaults.set(data, forKey: Self.vaultKey)
        defaults.removeObject(forKey: Self.legacyKey)
    }

    private func removeCredentials(for credentialID: String) throws {
        let status = SecItemDelete(keychainQuery(for: credentialID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StoreError.remove
        }
    }

    private func keychainQuery(for credentialID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: credentialID
        ]
    }
}

private enum StoreError: LocalizedError {
    case read
    case write
    case remove

    var errorDescription: String? {
        switch self {
        case .read: "无法恢复保存的连接，请重新登录。"
        case .write: "连接成功，但无法安全保存登录信息。请重试。"
        case .remove: "无法移除已保存的登录信息。请解锁设备后重试。"
        }
    }
}
