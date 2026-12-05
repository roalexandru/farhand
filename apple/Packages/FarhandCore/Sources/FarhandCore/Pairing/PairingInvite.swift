import CryptoKit
import Foundation

/// The QR payload (protocol README §4). The secret lives in the URL fragment.
public struct PairingInvite: Equatable, Sendable {
    public var hostDeviceID: String
    public var hostEd25519: Data
    public var hostX25519: Data
    public var inviteSecret: Data
    public var hostName: String
    public var apiBase: String
    /// `b=1`: this host ties its PairChallenge and PairResult to the client's request
    /// (F-17), and the client must then insist on it. Hosts before 0.1.11 don't say it.
    /// It travels in the QR, which the server never sees, so the server can't remove it
    /// to get the lenient treatment an older host needs.
    public var bindsCeremony: Bool

    public static let defaultLinkBase = "https://farhand.pmnotes.ai/pair"

    /// Proof that a pairing guest holds this invite, sent to the server when joining the
    /// host's room (protocol README §4): the first 16 bytes of
    /// SHA-256("farhand/v1/pairing-window" || 0x00 || secret). Devices without the
    /// invite can't take the room's few guest slots (security review F-09/F-24).
    public var windowToken: Data { Self.windowToken(for: inviteSecret) }

    public static func windowToken(for secret: Data) -> Data {
        Data(SHA256.hash(data: Domain.separated(Domain.pairingWindow, secret)).prefix(16))
    }

    public init(hostDeviceID: String, hostEd25519: Data, hostX25519: Data, inviteSecret: Data, hostName: String, apiBase: String = "",
                bindsCeremony: Bool = false) {
        self.bindsCeremony = bindsCeremony
        self.hostDeviceID = hostDeviceID
        self.hostEd25519 = hostEd25519
        self.hostX25519 = hostX25519
        self.inviteSecret = inviteSecret
        self.hostName = hostName
        self.apiBase = apiBase
    }

    public var url: URL {
        var c = URLComponents()
        c.queryItems = [
            URLQueryItem(name: "v", value: "1"),
            URLQueryItem(name: "h", value: hostDeviceID),
            URLQueryItem(name: "k", value: hostEd25519.base64URL),
            URLQueryItem(name: "x", value: hostX25519.base64URL),
            URLQueryItem(name: "s", value: inviteSecret.base64URL),
            URLQueryItem(name: "n", value: hostName),
        ] + (apiBase.isEmpty ? [] : [URLQueryItem(name: "u", value: apiBase)])
          + (bindsCeremony ? [URLQueryItem(name: "b", value: "1")] : [])
        // Encode like URLSearchParams (application/x-www-form-urlencoded) so every implementation agrees.
        let fragment = (c.queryItems ?? []).map { "\($0.name)=\(Self.formEncode($0.value ?? ""))" }.joined(separator: "&")
        return URL(string: "\(Self.defaultLinkBase)#\(fragment)")!
    }

    /// Parses a pairing link. Only `https://farhand.pmnotes.ai/pair#…` is accepted (the
    /// universal link the QR encodes). The `farhand://pair#…` custom scheme is accepted in
    /// DEBUG builds only: any installed app can register that scheme, so a release build
    /// must never treat it as a source of invites (security review F-04, F-06).
    public init(url: URL) throws {
        try self.init(url: url, allowDevScheme: Self.devSchemeAllowed)
    }

    #if DEBUG
    static let devSchemeAllowed = true
    #else
    static let devSchemeAllowed = false
    #endif

    /// Testable core of `init(url:)`; `allowDevScheme` is fixed by the build configuration in production.
    init(url: URL, allowDevScheme: Bool) throws {
        guard Self.isPairingLink(url, allowDevScheme: allowDevScheme) else { throw PairingError.malformed }
        guard let fragment = url.fragment, !fragment.isEmpty, fragment.utf8.count <= Self.maxFragmentBytes else { throw PairingError.malformed }
        var params: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            // A repeated key is ambiguous (which one did the user's Mac write?), so reject the link.
            guard params[kv[0]] == nil else { throw PairingError.malformed }
            params[kv[0]] = Self.formDecode(kv[1])
        }
        guard params["v"] == "1" else { throw PairingError.unsupportedVersion }
        guard let h = params["h"], let k = params["k"].flatMap(Data.init(base64URL:)),
              let x = params["x"].flatMap(Data.init(base64URL:)), let s = params["s"].flatMap(Data.init(base64URL:)),
              k.count == 32, x.count == 32, s.count == 16 else { throw PairingError.malformed }
        guard DeviceID.from(ed25519Public: k) == h else { throw PairingError.deviceIDMismatch }
        self.init(hostDeviceID: h, hostEd25519: k, hostX25519: x, inviteSecret: s,
                  hostName: Self.sanitizedName(params["n"] ?? ""), apiBase: params["u"] ?? "",
                  bindsCeremony: params["b"] == "1")
    }

    /// Generous bound; a real invite fragment is ~250 bytes.
    static let maxFragmentBytes = 2048
    static let maxNameLength = 64

    /// Strict check of everything outside the fragment: scheme, host, port, path, no
    /// credentials and no query. Host comparison is case-insensitive, as DNS is.
    static func isPairingLink(_ url: URL, allowDevScheme: Bool) -> Bool {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.user == nil, c.password == nil, c.query == nil, c.port == nil,
              let scheme = c.scheme?.lowercased() else { return false }
        switch scheme {
        case "https":
            guard let official = URL(string: defaultLinkBase), let host = c.host?.lowercased() else { return false }
            return host == official.host && (c.path == official.path || c.path == official.path + "/")
        case "farhand":
            // farhand://pair#…  (host "pair", empty path). Dev builds only.
            return allowDevScheme && c.host?.lowercased() == "pair" && (c.path.isEmpty || c.path == "/")
        default:
            return false
        }
    }

    /// Makes a peer-supplied Mac name safe to show and store: drops control and
    /// bidi-override characters (which can make one name render as another),
    /// collapses whitespace and caps the length. Falls back to "Mac".
    public static func sanitizedName(_ raw: String) -> String {
        let banned: Set<Unicode.Scalar> = ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
                                           "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{061C}", "\u{FEFF}"]
        var scalars = String.UnicodeScalarView()
        for u in raw.unicodeScalars where !banned.contains(u) {
            if CharacterSet.controlCharacters.contains(u) || CharacterSet.newlines.contains(u) {
                scalars.append(" ")
            } else {
                scalars.append(u)
            }
        }
        let collapsed = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let capped = String(collapsed.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
        return capped.isEmpty ? "Mac" : capped
    }

    static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "*-._")
        return s.addingPercentEncoding(withAllowedCharacters: allowed)!.replacingOccurrences(of: "%20", with: "+")
    }

    static func formDecode(_ s: String) -> String {
        s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? s
    }
}
