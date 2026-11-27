import Foundation

public struct APIError: Error, CustomStringConvertible, Sendable {
    public let status: Int
    public let code: String
    public let message: String
    public var description: String { "\(status) \(code): \(message)" }
}

struct APIErrorBody: Decodable {
    let error: String
    let message: String?
}

public struct IceServerConfig: Codable, Sendable, Equatable {
    public var urls: [String]
    public var username: String?
    public var credential: String?
}

public struct IceConfig: Sendable, Equatable {
    public var servers: [IceServerConfig]
    public var forceRelay: Bool

    public init(servers: [IceServerConfig], forceRelay: Bool) {
        self.servers = servers
        self.forceRelay = forceRelay
    }
}

public struct RemoteHost: Codable, Sendable, Equatable, Identifiable {
    public var id: String { deviceID }
    public var deviceID: String
    public var name: String
    public var platform: String
    public var online: Bool
    public var lastSeenMs: Int64
    public var ed25519Public: String

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id", name, platform, online, lastSeenMs = "last_seen_ms", ed25519Public = "ed25519_public"
    }
}

public struct PairedClient: Codable, Sendable, Equatable, Identifiable {
    public var id: String { deviceID }
    public var deviceID: String
    public var name: String
    public var platform: String
    public var pairedAtMs: Int64
    public var lastSeenMs: Int64

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id", name, platform, pairedAtMs = "paired_at_ms", lastSeenMs = "last_seen_ms"
    }
}

public enum PlatformName {
    public static var current: String {
        #if os(macOS)
        "PLATFORM_MACOS"
        #else
        "PLATFORM_IOS"
        #endif
    }

    public static var currentEnum: FHPlatform {
        #if os(macOS)
        .macos
        #else
        .ios
        #endif
    }
}

/// REST client for the Farhand Worker (protocol README §2). Handles device auth and token refresh.
public actor APIClient {
    public let baseURL: URL
    private let identity: DeviceIdentity
    private let deviceName: @Sendable () -> String
    private let session: URLSession
    private var token: String?
    private var tokenExpiry: Date = .distantPast

    public static let defaultBase = URL(string: "https://farhand.pmnotes.ai/api/v1")!

    public init(baseURL: URL = APIClient.defaultBase, identity: DeviceIdentity, deviceName: @escaping @Sendable () -> String,
                session: URLSession = .shared) {
        self.baseURL = baseURL
        self.identity = identity
        self.deviceName = deviceName
        self.session = session
    }

    /// API base from a pairing invite's `u` parameter (dev servers), else the default.
    public static func base(from apiBase: String) -> URL {
        guard !apiBase.isEmpty, let u = URL(string: apiBase) else { return defaultBase }
        return u
    }

    public func validToken() async throws -> String {
        if let token, tokenExpiry.timeIntervalSinceNow > 60 { return token }
        struct Challenge: Decodable { let challenge: String }
        let ch: Challenge = try await request("POST", "/auth/challenge", body: [String: String](), auth: false)
        let sig = try identity.sign(Domain.separated(Domain.auth, Data(ch.challenge.utf8)))
        struct TokenResp: Decodable { let token: String; let device_id: String; let expires_at_ms: Int64 }
        let body: [String: String] = [
            "challenge": ch.challenge,
            "ed25519_public": identity.ed25519Public.base64URL,
            "x25519_public": identity.x25519Public.base64URL,
            "signature": sig.base64URL,
            "name": deviceName(),
            "platform": PlatformName.current,
            "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
        ]
        let t: TokenResp = try await request("POST", "/auth/token", body: body, auth: false)
        token = t.token
        tokenExpiry = Date(timeIntervalSince1970: TimeInterval(t.expires_at_ms) / 1000)
        return t.token
    }

    public func invalidateToken() { token = nil }

    public func hosts() async throws -> [RemoteHost] {
        struct R: Decodable { let hosts: [RemoteHost] }
        let r: R = try await request("GET", "/hosts")
        return r.hosts
    }

    public func pairedClients() async throws -> [PairedClient] {
        struct R: Decodable { let clients: [PairedClient] }
        let r: R = try await request("GET", "/pairings")
        return r.clients
    }

    public func addPairing(client: FHDeviceInfo) async throws {
        struct OK: Decodable { let ok: Bool }
        let _: OK = try await request("POST", "/pairings", body: [
            "client_device_id": client.deviceID,
            "client_ed25519_public": client.keys.ed25519.base64URL,
            "client_name": client.name,
        ])
    }

    public func revokePairing(clientID: String) async throws {
        struct OK: Decodable { let ok: Bool }
        let _: OK = try await request("DELETE", "/pairings/\(clientID)")
    }

    public func iceConfig(forceRelay: Bool = false) async throws -> IceConfig {
        struct R: Decodable { let ice_servers: [IceServerConfig]; let force_relay: Bool }
        let r: R = try await request("GET", forceRelay ? "/ice?force_relay=1" : "/ice")
        return IceConfig(servers: r.ice_servers, forceRelay: r.force_relay)
    }

    public func linkApple(identityToken: String) async throws -> String {
        struct R: Decodable { let user_id: String }
        let r: R = try await request("POST", "/auth/apple", body: ["identity_token": identityToken])
        return r.user_id
    }

    /// WebSocket request for a room, with the bearer token attached.
    public func roomRequest(hostID: String) async throws -> URLRequest {
        let t = try await validToken()
        var comps = URLComponents(url: baseURL.appendingPathComponent("rooms/\(hostID)/ws"), resolvingAgainstBaseURL: false)!
        comps.scheme = comps.scheme == "http" ? "ws" : "wss"
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 10
        return req
    }

    // MARK: - plumbing

    private func request<T: Decodable>(_ method: String, _ path: String, auth: Bool = true) async throws -> T {
        try await request(method, path, body: Optional<[String: String]>.none, auth: auth)
    }

    private func request<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?, auth: Bool = true, retried: Bool = false) async throws -> T {
        let url = URL(string: baseURL.absoluteString + path)!
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 10
        if let body {
            req.httpBody = try JSONEncoder().encode(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if auth { req.setValue("Bearer \(try await validToken())", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && auth && !retried {
            token = nil
            return try await request(method, path, body: body, auth: auth, retried: true)
        }
        guard (200..<300).contains(status) else {
            let e = try? JSONDecoder().decode(APIErrorBody.self, from: data)
            throw APIError(status: status, code: e?.error ?? "http_\(status)", message: e?.message ?? "")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
