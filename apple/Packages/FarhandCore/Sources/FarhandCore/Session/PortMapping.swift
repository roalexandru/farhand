import Foundation

/// A UDP port forwarded on the host's router (NAT-PMP, PCP or UPnP): the router's
/// public `externalIP:externalPort` reaches this Mac's `internalPort`.
public struct PortMapping: Sendable, Equatable {
    public enum Method: String, Sendable { case pcp, natpmp, upnp }
    public var externalIP: String
    public var externalPort: UInt16
    public var internalPort: UInt16
    public var method: Method

    public init(externalIP: String, externalPort: UInt16, internalPort: UInt16, method: Method) {
        self.externalIP = externalIP
        self.externalPort = externalPort
        self.internalPort = internalPort
        self.method = method
    }
}

/// Forwards a port on the router for the length of a session (FarhandHost's
/// `RouterPortMapper`). `map` returns nil when the router can't or won't, or when the
/// router itself is behind another NAT (the mapping would be useless).
public protocol HostPortMapper: AnyObject, Sendable {
    func map(udpPort: UInt16, localIP: String) async -> PortMapping?
    /// Removes every mapping (end of session). Returns at once; the work runs in the background.
    func releaseAll()
}

/// The pieces of an ICE candidate line the host needs to advertise a mapped port.
public struct ICECandidateLine: Equatable, Sendable {
    public var foundation: String
    public var component: Int
    public var transport: String
    public var priority: UInt32
    public var address: String
    public var port: UInt16
    public var type: String

    /// Parses "candidate:<foundation> <component> <transport> <priority> <address> <port> typ <type> ...".
    public init?(_ line: String) {
        var s = Substring(line)
        if s.hasPrefix("a=") { s = s.dropFirst(2) }
        guard s.hasPrefix("candidate:") else { return nil }
        let f = s.dropFirst("candidate:".count).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard f.count >= 8, f[6] == "typ", let comp = Int(f[1]), let prio = UInt32(f[3]), let port = UInt16(f[5]) else { return nil }
        foundation = f[0]; component = comp; transport = f[2].lowercased(); priority = prio
        address = f[4]; self.port = port; type = f[7]
    }

    /// A local IPv4 UDP host candidate: the socket a router mapping can point at.
    public var isMappableHost: Bool {
        type == "host" && transport == "udp" && !address.contains(":") && IPAddressKind.isLocal(address)
    }

    /// Whether a candidate the *peer* sent may be handed to WebRTC (security review F-44).
    /// A paired peer's candidates are signed, but they still name the addresses this
    /// device will send connectivity checks to, so the ones that can't be a peer are
    /// dropped: loopback (this device's own services), the unspecified address,
    /// multicast and broadcast, the reserved 240/4 block, and port 0. Private, link-local,
    /// CGNAT and public addresses stay (LAN and internet paths), and so do mDNS names
    /// (`<uuid>.local`, which browsers and WebRTC use to hide LAN addresses). Any other
    /// host name is dropped: DNS could point it anywhere.
    public var isAcceptableRemote: Bool {
        guard port != 0, transport == "udp" || transport == "tcp" else { return false }
        return Self.isAcceptableRemoteAddress(address)
    }

    static func isAcceptableRemoteAddress(_ address: String) -> Bool {
        // Plain addresses only: no zone ("fe80::1%en0", which inet_pton takes on macOS).
        guard !address.contains("%") else { return false }
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            return isAcceptableIPv4(UInt32(bigEndian: v4.s_addr))
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, address, &v6) == 1 {
            let b = withUnsafeBytes(of: &v6) { Array($0) }
            // IPv4-mapped (::ffff:a.b.c.d) and the deprecated IPv4-compatible (::a.b.c.d)
            // forms are judged as the IPv4 address they carry; "::" and "::1" fall out here too.
            if b[0..<10].allSatisfy({ $0 == 0 }), (b[10] == 0xFF && b[11] == 0xFF) || (b[10] == 0 && b[11] == 0) {
                if b[10] == 0, b[12...].dropLast().allSatisfy({ $0 == 0 }), b[15] <= 1 { return false }   // :: and ::1
                return isAcceptableIPv4(UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]))
            }
            return b[0] != 0xFF   // multicast
        }
        return isMDNSName(address)
    }

    private static func isAcceptableIPv4(_ a: UInt32) -> Bool {
        switch a >> 24 {
        case 0, 127: false          // "this network" (0.0.0.0/8) and loopback
        case 224...255: false       // multicast, reserved, limited broadcast
        default: true
        }
    }

    /// One label plus ".local", in the letters an mDNS candidate name uses.
    private static func isMDNSName(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasSuffix(".local"), lower.utf8.count <= 80 else { return false }
        let label = lower.dropLast(".local".count)
        return !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// `sdp` without the `a=candidate` lines a peer shouldn't be able to give us: the
    /// same rule as for trickled candidates, for the ones written into an offer or answer.
    public static func removingUnacceptableCandidates(fromSDP sdp: String) -> String {
        guard sdp.contains("a=candidate:") else { return sdp }
        let separator = sdp.contains("\r\n") ? "\r\n" : "\n"
        return sdp.components(separatedBy: separator).filter { line in
            guard line.hasPrefix("a=candidate:") else { return true }
            return ICECandidateLine(line)?.isAcceptableRemote == true
        }.joined(separator: separator)
    }

    /// The server-reflexive candidate for `mapping`, advertised alongside the host's own
    /// candidates. Priority follows RFC 8445 (type preference 100 for srflx), so ICE
    /// tries it after host candidates and well before relay (type preference 0).
    public static func mapped(from host: ICECandidateLine, _ m: PortMapping) -> String {
        let localPref: UInt32 = 65_000          // above libwebrtc's own srflx (from STUN) on the same network
        let priority = (UInt32(100) << 24) | (localPref << 8) | UInt32(256 - host.component)
        return "candidate:fh\(m.method.rawValue)\(m.externalPort) \(host.component) udp \(priority) \(m.externalIP) \(m.externalPort) typ srflx raddr \(host.address) rport \(host.port) generation 0"
    }
}
