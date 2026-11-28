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

    /// The server-reflexive candidate for `mapping`, advertised alongside the host's own
    /// candidates. Priority follows RFC 8445 (type preference 100 for srflx), so ICE
    /// tries it after host candidates and well before relay (type preference 0).
    public static func mapped(from host: ICECandidateLine, _ m: PortMapping) -> String {
        let localPref: UInt32 = 65_000          // above libwebrtc's own srflx (from STUN) on the same network
        let priority = (UInt32(100) << 24) | (localPref << 8) | UInt32(256 - host.component)
        return "candidate:fh\(m.method.rawValue)\(m.externalPort) \(host.component) udp \(priority) \(m.externalIP) \(m.externalPort) typ srflx raddr \(host.address) rport \(host.port) generation 0"
    }
}
