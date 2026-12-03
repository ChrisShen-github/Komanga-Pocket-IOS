import Foundation
import Security

@MainActor
struct ConnectionStore {
    private struct Record: Codable {
        let profile: ServerProfile
        let credentialID: String
    }

    private static let recordKey = "komga.activeConnection"
    private static let service = "com.chrisshen.komangapocket.komga"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var lastAddress: String? {
        (try? loadRecord())?.profile.baseURL.absoluteString
    }

    func load() throws -> (ServerProfile, ServerCredentials)? {
        guard let record = try loadRecord() else { return nil }

        var query = keychainQuery(for: record.credentialID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            throw StoreError.read
        }

        do {
            let credentials = try JSONDecoder().decode(ServerCredentials.self, from: data)
            return (record.profile, credentials)
        } catch {
            throw StoreError.read
        }
    }

    func save(profile: ServerProfile, credentials: ServerCredentials) throws {
        let previous = try? loadRecord()
        // A new entry keeps the previous server paired with its original credentials until the new record is active.
        let record = Record(profile: profile, credentialID: UUID().uuidString)
        let recordData: Data
        let credentialData: Data
        do {
            recordData = try JSONEncoder().encode(record)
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

        defaults.set(recordData, forKey: Self.recordKey)
        if let previous {
            try? removeCredentials(for: previous.credentialID)
        }
    }

    func clear() throws {
        if let record = try loadRecord() {
            try removeCredentials(for: record.credentialID)
        }
        defaults.removeObject(forKey: Self.recordKey)
    }

    private func loadRecord() throws -> Record? {
        guard let data = defaults.data(forKey: Self.recordKey) else { return nil }
        do {
            return try JSONDecoder().decode(Record.self, from: data)
        } catch {
            throw StoreError.read
        }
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
