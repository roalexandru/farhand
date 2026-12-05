import Foundation

/// Which server a pairing invite's `u` parameter may point a client at (security review
/// F-33). The value comes from a QR code or a pasted link, so it is attacker-chosen.
///
/// - Release builds: only the official server, written exactly as
///   `https://farhand.pmnotes.ai/api/v1` (no port, user, query, fragment or other path).
/// - Debug builds also take a server on this machine (`localhost`, `127.0.0.1`, `[::1]`,
///   http or https, any port), which is what `wrangler dev`, `scripts/test-all.sh` and the
///   end-to-end suite use. Nothing else: a Debug build can't be sent to another machine.
///
/// Anything refused becomes "" (the official server). What is accepted is returned in
/// one canonical spelling, and that, never the raw text, is what gets stored with the
/// paired Mac.
public enum APIBasePolicy {
    public static let path = "/api/v1"

    public static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// The canonical base to use and store: "" for the official server.
    public static func allowed(_ apiBase: String, debugBuild: Bool = isDebugBuild) -> String {
        guard !apiBase.isEmpty, apiBase.utf8.count <= 200,
              // No whitespace, control characters or backslashes, which URL parsers disagree on.
              apiBase.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 && $0.value != 0x7F && $0 != "\\" }),
              let c = URLComponents(string: apiBase),
              let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.percentEncodedPath == path,
              var host = c.host?.lowercased(), !host.isEmpty else { return "" }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if let official = APIClient.defaultBase.host, host == official {
            guard scheme == "https", c.port == nil || c.port == 443 else { return "" }
            return ""   // the default, however it was spelled
        }
        guard debugBuild, ["localhost", "127.0.0.1", "::1"].contains(host) else { return "" }
        if let port = c.port, !(1...65535).contains(port) { return "" }
        let canonical = "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)\(c.port.map { ":\($0)" } ?? "")\(path)"
        return URL(string: canonical) == nil ? "" : canonical
    }
}
