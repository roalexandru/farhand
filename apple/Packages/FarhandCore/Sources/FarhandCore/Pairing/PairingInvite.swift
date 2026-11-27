import Foundation

/// The QR payload (protocol README §4). The secret lives in the URL fragment.
public struct PairingInvite: Equatable, Sendable {
    public var hostDeviceID: String
    public var hostEd25519: Data
    public var hostX25519: Data
    public var inviteSecret: Data
    public var hostName: String
    public var apiBase: String

    public static let defaultLinkBase = "https://farhand.pmnotes.ai/pair"

    public init(hostDeviceID: String, hostEd25519: Data, hostX25519: Data, inviteSecret: Data, hostName: String, apiBase: String = "") {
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
        // Encode like URLSearchParams (application/x-www-form-urlencoded) so every implementation agrees.
        let fragment = (c.queryItems ?? []).map { "\($0.name)=\(Self.formEncode($0.value ?? ""))" }.joined(separator: "&")
        return URL(string: "\(Self.defaultLinkBase)#\(fragment)")!
    }

    /// Accepts the https link or the farhand:// custom scheme with the same fragment.
    public init(url: URL) throws {
        guard let fragment = url.fragment, !fragment.isEmpty else { throw PairingError.malformed }
        var params: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            params[kv[0]] = Self.formDecode(kv[1])
        }
        guard params["v"] == "1" else { throw PairingError.unsupportedVersion }
        guard let h = params["h"], let k = params["k"].flatMap(Data.init(base64URL:)),
              let x = params["x"].flatMap(Data.init(base64URL:)), let s = params["s"].flatMap(Data.init(base64URL:)),
              k.count == 32, x.count == 32, s.count == 16 else { throw PairingError.malformed }
        guard DeviceID.from(ed25519Public: k) == h else { throw PairingError.deviceIDMismatch }
        self.init(hostDeviceID: h, hostEd25519: k, hostX25519: x, inviteSecret: s, hostName: params["n"] ?? "Mac", apiBase: params["u"] ?? "")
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
