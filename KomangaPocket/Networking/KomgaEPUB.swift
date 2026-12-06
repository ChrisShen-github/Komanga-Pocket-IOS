import Foundation

struct KomgaEPUBDevice: Codable, Sendable {
    let id: String
    let name: String
}

struct KomgaEPUBLocation: Codable, Sendable {
    var fragments: [String]? = nil
    var position: Int? = nil
    var progression: Double? = nil
    var totalProgression: Double? = nil
}

struct KomgaEPUBLocator: Codable, Sendable {
    let href: String
    let type: String
    var title: String? = nil
    var locations = KomgaEPUBLocation()

    init(href: String, type: String, title: String? = nil, locations: KomgaEPUBLocation = .init()) {
        self.href = href
        self.type = type
        self.title = title
        self.locations = locations
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        href = try values.decode(String.self, forKey: .href)
        type = try values.decode(String.self, forKey: .type)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        locations = try values.decodeIfPresent(KomgaEPUBLocation.self, forKey: .locations) ?? .init()
    }
}

struct KomgaEPUBProgression: Codable, Sendable {
    let modified: Date
    let device: KomgaEPUBDevice
    let locator: KomgaEPUBLocator
}

enum KomgaEPUBError: LocalizedError {
    case resourceUnavailable
    case progressConflict

    var errorDescription: String? {
        switch self {
        case .resourceUnavailable: "这个 EPUB 资源暂时无法读取。"
        case .progressConflict: "Komga 上已有更新的阅读进度。"
        }
    }
}

struct KomgaEPUBAccess: Sendable {
    enum Endpoint: Sendable {
        case manifest, resource, positions, progression
    }

    typealias Request = @Sendable (URL, Endpoint, String?, Data?) async throws -> (Data, HTTPURLResponse)

    let scope: PocketProgressScope
    let manifestURL: URL
    let resourceRoot: URL

    private let positionsURL: URL
    private let progressionURL: URL
    private let request: Request

    init(scope: PocketProgressScope, bookURL: URL, request: @escaping Request) {
        self.scope = scope
        manifestURL = bookURL.appending(path: "manifest/epub", directoryHint: .notDirectory)
        resourceRoot = bookURL.appending(path: "resource", directoryHint: .isDirectory)
        positionsURL = bookURL.appending(path: "positions", directoryHint: .notDirectory)
        progressionURL = bookURL.appending(path: "progression", directoryHint: .notDirectory)
        self.request = request
    }

    func data(for url: URL, range: String? = nil) async throws -> (Data, HTTPURLResponse) {
        let result: (Data, HTTPURLResponse)
        if url == manifestURL, range == nil {
            result = try await request(manifestURL, .manifest, nil, nil)
        } else {
            guard let relativePath = relativeResource(for: url),
                  let canonicalURL = resourceURL(for: relativePath),
                  var components = URLComponents(url: canonicalURL, resolvingAgainstBaseURL: false) else {
                throw KomgaEPUBError.resourceUnavailable
            }
            components.fragment = nil
            guard let endpoint = components.url else { throw KomgaEPUBError.resourceUnavailable }
            result = try await request(endpoint, .resource, range, nil)
        }
        guard !result.0.isEmpty else { throw KomgaConnectionError.invalidResponse }
        return result
    }

    func positions() async throws -> [KomgaEPUBLocator] {
        struct PositionList: Decodable { let positions: [KomgaEPUBLocator] }
        let (data, _) = try await request(positionsURL, .positions, nil, nil)
        return try Self.decode(PositionList.self, from: data).positions
    }

    func progression() async throws -> KomgaEPUBProgression? {
        let (data, response) = try await request(progressionURL, .progression, nil, nil)
        guard response.statusCode != 204 else { return nil }
        return try Self.decode(KomgaEPUBProgression.self, from: data)
    }

    func saveProgression(_ value: KomgaEPUBProgression) async throws {
        guard resourceURL(for: value.locator.href) != nil,
              let progression = value.locator.locations.progression,
              (0...1).contains(progression) else {
            throw KomgaConnectionError.progressRejected
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(Self.dateFormatter(fractional: true).string(from: date))
        }
        _ = try await request(progressionURL, .progression, nil, try encoder.encode(value))
    }

    func resourceURL(for relativePath: String) -> URL? {
        guard let relative = URLComponents(string: relativePath), relative.scheme == nil,
              relative.host == nil, relative.port == nil, relative.user == nil, relative.password == nil,
              relative.percentEncodedQuery == nil, Self.validRelativePath(relative.percentEncodedPath),
              var base = URLComponents(url: resourceRoot, resolvingAgainstBaseURL: false) else { return nil }
        base.percentEncodedPath += relative.percentEncodedPath
        base.percentEncodedFragment = relative.percentEncodedFragment
        return base.url
    }

    func relativeResource(for url: URL) -> String? {
        guard let base = URLComponents(url: resourceRoot, resolvingAgainstBaseURL: false),
              let candidate = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: false),
              candidate.scheme?.lowercased() == base.scheme?.lowercased(),
              candidate.host?.lowercased() == base.host?.lowercased(),
              (candidate.port ?? 443) == (base.port ?? 443),
              candidate.user == nil, candidate.password == nil, candidate.percentEncodedQuery == nil,
              candidate.percentEncodedPath.hasPrefix(base.percentEncodedPath) else { return nil }
        let suffix = String(candidate.percentEncodedPath.dropFirst(base.percentEncodedPath.count))
        guard Self.validRelativePath(suffix) else { return nil }
        return suffix + (candidate.percentEncodedFragment.map { "#\($0)" } ?? "")
    }

    private static func validRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { encoded in
            var segment = String(encoded)
            // Check every decoding layer, since reverse proxies can decode a path before Komga does.
            while true {
                guard !segment.isEmpty, segment != ".", segment != "..",
                      !segment.contains("/"), !segment.contains("\\"),
                      segment.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
                guard let decoded = segment.removingPercentEncoding, decoded != segment else { return true }
                segment = decoded
            }
        }
    }

    private static func dateFormatter(fractional: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = Self.dateFormatter(fractional: true).date(from: raw)
                    ?? Self.dateFormatter(fractional: false).date(from: raw) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid Komga progression date")
            }
            return date
        }
        do { return try decoder.decode(type, from: data) }
        catch { throw KomgaConnectionError.invalidResponse }
    }
}
