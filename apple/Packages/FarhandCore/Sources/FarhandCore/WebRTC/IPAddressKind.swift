import Foundation

/// Classifies IP address strings (as WebRTC stats and candidates print them).
public enum IPAddressKind {
    /// Private, link-local, unique-local, CGNAT or loopback: not reachable from the internet.
    public static func isLocal(_ address: String) -> Bool {
        let a = address.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if a.contains(":") {
            return a == "::1" || a.hasPrefix("fe8") || a.hasPrefix("fe9") || a.hasPrefix("fea") || a.hasPrefix("feb")
                || a.hasPrefix("fc") || a.hasPrefix("fd")
        }
        let p = a.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        switch (p[0], p[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true      // carrier-grade NAT
        default: return false
        }
    }

    /// True for a public IPv4 address (dotted quad, not `isLocal`).
    public static func isPublicIPv4(_ address: String) -> Bool {
        address.split(separator: ".").compactMap { Int($0) }.count == 4 && !isLocal(address)
    }
}
