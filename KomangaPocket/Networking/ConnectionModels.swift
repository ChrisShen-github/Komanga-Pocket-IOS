import Foundation

struct ServerCredentials: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case password
        case apiKey
    }

    let kind: Kind
    let username: String
    let secret: String
}

struct ServerProfile: Codable, Equatable, Sendable {
    let baseURL: URL
    let account: KomgaAccount
}

struct SavedKomgaServer: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    let profile: ServerProfile

    var displayName: String { name.isEmpty ? profile.baseURL.host ?? profile.baseURL.absoluteString : name }
    var scope: PocketProgressScope { PocketProgressScope(server: profile.baseURL, accountID: profile.account.id) }
}

struct KomgaAccount: Codable, Equatable, Sendable {
    let id: String
    let email: String
    let roles: [String]

    var canStreamPages: Bool { roles.contains("PAGE_STREAMING") }
    var canDownloadFiles: Bool { roles.contains("FILE_DOWNLOAD") }
}

struct KomgaLibrary: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

struct KomgaConnection: Sendable {
    let profile: ServerProfile
    let libraries: [KomgaLibrary]
}
