import CryptoKit
import Foundation

/// The version a device reports to the Worker when it registers or pairs.
public enum AppVersion {
    /// The app's marketing version; "test" outside a Farhand app bundle (`swift test`, xctest),
    /// "dev" in a Debug build, "sim" in the Simulator and "vm" in a virtual Mac, so none counts as a user: the Worker leaves both out
    /// of product analytics, like any version that was never published, and files their
    /// telemetry under its dev channel.
    public static var current: String { forBundle(.main) }

    /// Compiled as a Debug build (simulator and device installs from Xcode). Published
    /// builds (Developer ID, TestFlight, App Store) are Release.
    public static let isDebugBuild: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    /// Where a Release build runs when it isn't a person's device: the iOS Simulator ("sim")
    /// or a virtual Mac ("vm", such as the test VM). Published builds run there for store
    /// screenshots and end-to-end tests, and their version alone would count them as users.
    public enum Environment: Sendable { case device, simulator, virtualMachine }

    public static let environment: Environment = {
        #if targetEnvironment(simulator)
        return .simulator
        #elseif os(macOS)
        var present: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1 ? .virtualMachine : .device
        #else
        return .device
        #endif
    }()

    static func forBundle(_ bundle: Bundle, debugBuild: Bool = isDebugBuild, environment: Environment = environment) -> String {
        guard bundle.bundleIdentifier?.hasPrefix("ai.pmnotes.farhand.") == true else { return "test" }
        if debugBuild { return "dev" }
        switch environment {
        case .simulator: return "sim"
        case .virtualMachine: return "vm"
        case .device: return bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        }
    }
}

public struct APIError: Error, CustomStringConvertible, Sendable {
    public let status: Int
    public let code: String
    public let message: String
    /// Seconds from a 429 `Retry-After` header: callers must not retry sooner.
    public var retryAfter: TimeInterval? = nil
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

/// Sign in with Apple, bound to one device and one server challenge (security review F-25).
public enum AppleSignIn {
    public static let nonceDomain = "farhand/v1/apple-nonce"

    /// Lowercase hex of SHA-256("farhand/v1/apple-nonce" ‖ 0x00 ‖ challenge ‖ "|" ‖ device_id):
    /// the same construction as the Worker's `appleNonce` (worker/src/apple.ts).
    public static func nonce(challenge: String, deviceID: String) -> String {
        SHA256.hash(data: Domain.separated(nonceDomain, Data("\(challenge)|\(deviceID)".utf8)))
            .map { String(format: "%02x", $0) }.joined()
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
        do {
            return try await authenticate()
        } catch let e as APIError where e.status == 401 && e.code == "challenge_used" {
            // Challenges are single-use (protocol README §2); fetch a fresh one once.
            return try await authenticate()
        }
    }

    private func authenticate() async throws -> String {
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
            "app_version": AppVersion.current,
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

    /// Client side of Forget: removes this device's pairing with `hostID` on the server, so
    /// the host can't restore it without a new pairing this device takes part in.
    public func removeHost(hostID: String) async throws {
        struct OK: Decodable { let ok: Bool }
        let _: OK = try await request("DELETE", "/pairings/\(hostID)?as=client")
    }

    public func iceConfig(forceRelay: Bool = false) async throws -> IceConfig {
        struct R: Decodable { let ice_servers: [IceServerConfig]; let force_relay: Bool }
        let r: R = try await request("GET", forceRelay ? "/ice?force_relay=1" : "/ice")
        return IceConfig(servers: r.ice_servers, forceRelay: r.force_relay)
    }

    /// A fresh server challenge for Sign in with Apple, and the nonce to put in
    /// `ASAuthorizationAppleIDRequest.nonce` (Apple copies it into the identity token
    /// unchanged). Pass the challenge on to `linkApple` with the token.
    public func appleLinkChallenge() async throws -> (challenge: String, nonce: String) {
        struct Challenge: Decodable { let challenge: String }
        let ch: Challenge = try await request("POST", "/auth/challenge", body: [String: String](), auth: false)
        return (ch.challenge, AppleSignIn.nonce(challenge: ch.challenge, deviceID: identity.deviceID))
    }

    /// Links this device to the Apple ID behind `identityToken`. With `challenge` (from
    /// `appleLinkChallenge`, whose nonce the token must carry) the Worker checks that the
    /// token was made for this device and this moment, once (security review F-25).
    public func linkApple(identityToken: String, challenge: String? = nil) async throws -> String {
        struct R: Decodable { let user_id: String }
        var body = ["identity_token": identityToken]
        if let challenge { body["challenge"] = challenge }
        let r: R = try await request("POST", "/auth/apple", body: body)
        return r.user_id
    }

    /// "Unlink Apple ID": removes this device's link to its Apple ID on the server
    /// (F-37). True if there was one.
    @discardableResult
    public func unlinkApple() async throws -> Bool {
        struct R: Decodable { let ok: Bool; let unlinked: Bool? }
        let r: R = try await request("DELETE", "/auth/apple")
        return r.unlinked ?? false
    }

    /// WebSocket request for a room, with the bearer token attached.
    public func roomRequest(hostID: String, windowToken: Data? = nil) async throws -> URLRequest {
        let t = try await validToken()
        var comps = URLComponents(url: baseURL.appendingPathComponent("rooms/\(hostID)/ws"), resolvingAgainstBaseURL: false)!
        comps.scheme = comps.scheme == "http" ? "ws" : "wss"
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        if let windowToken, !windowToken.isEmpty {
            req.setValue(windowToken.map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "X-Farhand-Window")
        }
        req.timeoutInterval = 10
        return req
    }

    // MARK: - telemetry (protocol/telemetry/events.json `endpoints`)

    /// POST /telemetry. A 429 is thrown at once with `retryAfter` (the caller backs off),
    /// never waited out inline.
    public func sendTelemetryBatch(_ body: Data) async throws -> TelemetryBatchResult {
        let data = try await rawRequest("POST", "/telemetry", json: body)
        return (try? JSONDecoder().decode(TelemetryBatchResult.self, from: data)) ?? TelemetryBatchResult(accepted: 0, rejected: 0)
    }

    /// PUT /telemetry/preference {enabled} -> 204.
    public func putTelemetryPreference(enabled: Bool) async throws {
        _ = try await rawRequest("PUT", "/telemetry/preference", json: try JSONEncoder().encode(["enabled": enabled]))
    }

    /// POST /telemetry/diagnostics -> 202.
    public func sendTelemetryDiagnostic(_ body: Data) async throws {
        _ = try await rawRequest("POST", "/telemetry/diagnostics", json: body)
    }

    /// Authenticated JSON request that may answer with an empty body (202/204).
    private func rawRequest(_ method: String, _ path: String, json: Data, retried: Bool = false) async throws -> Data {
        let url = URL(string: baseURL.absoluteString + path)!
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 15
        req.httpBody = json
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(try await validToken())", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 401 && !retried {
            token = nil
            return try await rawRequest(method, path, json: json, retried: true)
        }
        guard (200..<300).contains(status) else {
            let e = try? JSONDecoder().decode(APIErrorBody.self, from: data)
            let wait = status == 429 ? Self.retryAfter(http?.value(forHTTPHeaderField: "Retry-After")) : nil
            throw APIError(status: status, code: e?.error ?? "http_\(status)", message: e?.message ?? "", retryAfter: wait)
        }
        return data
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
        if status == 429 {
            // Rate limited: honour Retry-After. A short wait is absorbed here once; a long one is
            // returned to the caller (which polls on its own schedule) instead of retrying in a loop.
            let wait = Self.retryAfter((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"))
            if !retried, wait <= Self.maxInlineRetryWait {
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                return try await request(method, path, body: body, auth: auth, retried: true)
            }
            let e = try? JSONDecoder().decode(APIErrorBody.self, from: data)
            throw APIError(status: status, code: e?.error ?? "rate_limited", message: e?.message ?? "", retryAfter: wait)
        }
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

    /// Longest 429 wait absorbed inside one call; longer ones are thrown with `retryAfter`.
    static let maxInlineRetryWait: TimeInterval = 5

    /// Seconds from a `Retry-After` header (delta-seconds form); 1 s if missing or unparsable,
    /// capped at one hour so a hostile value can't park a caller forever.
    static func retryAfter(_ header: String?) -> TimeInterval {
        guard let header, let v = Double(header.trimmingCharacters(in: .whitespaces)), v.isFinite, v >= 0 else { return 1 }
        return min(v, 3600)
    }
}

extension APIClient: TelemetryTransport {}
