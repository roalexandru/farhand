import Darwin
import FarhandCore
import Foundation
import os
import SystemConfiguration

/// Forwards a UDP port on the home router for the length of a session, so a client on
/// another network (5G) can reach the Mac directly instead of through the TURN relay.
/// Tries PCP (RFC 6887), then NAT-PMP (RFC 6886), then UPnP IGD. Mappings last an hour,
/// are refreshed at half-life while the session runs and are deleted when it ends.
/// It gives up (nil) when the router answers none of them, or when the router's own
/// "external" address is private (double NAT: the mapping would lead nowhere).
public final class RouterPortMapper: HostPortMapper, @unchecked Sendable {
    /// Where the router is and which addresses this Mac has on its network. Injected in tests.
    public struct Network: Sendable {
        public var gateway: String
        public var localAddresses: [String]
        public init(gateway: String, localAddresses: [String]) {
            self.gateway = gateway
            self.localAddresses = localAddresses
        }
    }

    public struct Config: Sendable {
        public var network: @Sendable () -> Network?
        public var pcpPort: UInt16 = NATPMP.port
        public var ssdp: (address: String, port: UInt16) = (UPnPIGD.ssdpAddress, UPnPIGD.ssdpPort)
        public var waits: [TimeInterval] = [0.25, 0.5, 1]
        public var ssdpWait: TimeInterval = 1.5
        public var httpTimeout: TimeInterval = 3
        public var lifetime: UInt32 = 3600
        /// A router that answered nothing isn't asked again for this long.
        public var negativeCacheTTL: TimeInterval = 600
        public var requirePublicExternalIP = true

        public init(network: @escaping @Sendable () -> Network? = RouterPortMapper.systemNetwork) {
            self.network = network
        }
    }

    private struct Active {
        var mapping: PortMapping
        var localIP: String
        var gateway: String
        var nonce: [UInt8]
        var upnp: UPnPIGD.Service?
    }

    private let config: Config
    private let queue = DispatchQueue(label: "ai.pmnotes.farhand.portmap")
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "portmap")
    // Guarded by `queue`.
    private var active: [UInt16: Active] = [:]
    private var epoch = 0
    private var refreshTimer: DispatchSourceTimer?
    private var unreachable: [String: Date] = [:]
    private var upnpService: [String: UPnPIGD.Service] = [:]

    public init(config: Config = Config()) {
        self.config = config
    }

    public func map(udpPort: UInt16, localIP: String) async -> PortMapping? {
        await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: self.mapOnQueue(udpPort, localIP)) }
        }
    }

    public func releaseAll() {
        queue.async {
            self.epoch += 1
            self.refreshTimer?.cancel()
            self.refreshTimer = nil
            let all = self.active.values
            self.active.removeAll()
            for a in all { self.delete(a) }
        }
    }

    // MARK: - Mapping (on `queue`)

    private func mapOnQueue(_ port: UInt16, _ localIP: String) -> PortMapping? {
        if let a = active[port], a.localIP == localIP { return a.mapping }
        guard let net = config.network(), net.localAddresses.contains(localIP) else { return nil }
        let gw = net.gateway
        if let since = unreachable[gw], Date().timeIntervalSince(since) < config.negativeCacheTTL { return nil }

        var nonce = [UInt8](repeating: 0, count: 12)
        arc4random_buf(&nonce, nonce.count)
        var result: Active?
        if let m = pcp(gw, localIP, port, port, config.lifetime, nonce) {
            result = Active(mapping: m, localIP: localIP, gateway: gw, nonce: nonce, upnp: nil)
        } else if let m = natpmp(gw, localIP, port, port, config.lifetime) {
            result = Active(mapping: m, localIP: localIP, gateway: gw, nonce: nonce, upnp: nil)
        } else if let (m, svc) = upnp(gw, localIP, port) {
            result = Active(mapping: m, localIP: localIP, gateway: gw, nonce: nonce, upnp: svc)
        }
        guard let a = result else {
            log.info("router \(gw, privacy: .public) offers no port mapping (PCP, NAT-PMP, UPnP)")
            unreachable[gw] = Date()
            return nil
        }
        if config.requirePublicExternalIP, !IPAddressKind.isPublicIPv4(a.mapping.externalIP) {
            log.info("router's external address is private (double NAT); not using the mapping")
            delete(a)
            unreachable[gw] = Date()
            return nil
        }
        log.info("mapped UDP \(port) -> \(a.mapping.externalPort) via \(a.mapping.method.rawValue, privacy: .public)")
        active[port] = a
        scheduleRefresh()
        return a.mapping
    }

    private func pcp(_ gw: String, _ local: String, _ port: UInt16, _ ext: UInt16, _ life: UInt32, _ nonce: [UInt8]) -> PortMapping? {
        guard let req = PCP.mapUDPRequest(clientIP: local, internalPort: port, suggestedExternal: ext, lifetime: life, nonce: nonce),
              let resp = LANSocket.exchange(req, with: gw, port: config.pcpPort, bindTo: local, waits: config.waits,
                                            accept: { PCP.parseMap($0, nonce: nonce, internalPort: port) != nil || PCP.isUnsupportedVersion($0) }),
              let m = PCP.parseMap(resp, nonce: nonce, internalPort: port), m.result == 0, life == 0 || m.lifetime > 0 else { return nil }
        return PortMapping(externalIP: m.externalIP, externalPort: m.externalPort, internalPort: port, method: .pcp)
    }

    private func natpmp(_ gw: String, _ local: String, _ port: UInt16, _ ext: UInt16, _ life: UInt32) -> PortMapping? {
        let req = NATPMP.mapUDPRequest(internalPort: port, suggestedExternal: ext, lifetime: life)
        // NAT-PMP has no nonce: the answer is tied to the request by coming from the
        // router's port to this socket (connected, see LANSocket.exchange), by its opcode
        // and by the internal port asked for (S6).
        guard let resp = LANSocket.exchange(req, with: gw, port: config.pcpPort, bindTo: local, waits: config.waits,
                                            accept: { NATPMP.parseMapUDP($0, internalPort: port, requestedLifetime: life) != nil
                                                || NATPMP.isMapUDPResponse($0) && NATPMP.parseMapUDP($0) == nil }),
              let m = NATPMP.parseMapUDP(resp, internalPort: port, requestedLifetime: life) else { return nil }
        if life == 0 { return PortMapping(externalIP: "", externalPort: m.externalPort, internalPort: port, method: .natpmp) }
        guard let ipResp = LANSocket.exchange(NATPMP.externalAddressRequest(), with: gw, port: config.pcpPort, bindTo: local,
                                              waits: config.waits, accept: { NATPMP.parseExternalAddress($0) != nil }),
              let ip = NATPMP.parseExternalAddress(ipResp),
              // Same router, a moment later: its clock didn't run backwards (it would after
              // a restart, which also drops the mapping just made).
              let mapped = NATPMP.epoch(resp), let asked = NATPMP.epoch(ipResp), asked >= mapped else {
            _ = natpmp(gw, local, port, 0, 0)
            return nil
        }
        return PortMapping(externalIP: ip, externalPort: m.externalPort, internalPort: port, method: .natpmp)
    }

    private func upnp(_ gw: String, _ local: String, _ port: UInt16) -> (PortMapping, UPnPIGD.Service)? {
        guard let svc = upnpService[gw] ?? discoverUPnP(gw, local) else { return nil }
        upnpService[gw] = svc
        guard let ipXML = soap(svc, UPnPIGD.getExternalIP(service: svc.type)),
              let ip = UPnPIGD.value("NewExternalIPAddress", in: ipXML), !ip.isEmpty else { return nil }
        var candidates: [UInt16] = [port]
        for _ in 0..<3 { candidates.append(UInt16.random(in: 49152...65535)) }
        for ext in candidates {
            switch addUPnP(svc, ext, port, local) {
            case .ok: return (PortMapping(externalIP: ip, externalPort: ext, internalPort: port, method: .upnp), svc)
            case .conflict: continue
            case .failed: return nil
            }
        }
        return nil
    }

    private enum AddResult { case ok, conflict, failed }

    private func addUPnP(_ svc: UPnPIGD.Service, _ ext: UInt16, _ port: UInt16, _ local: String) -> AddResult {
        var lease = config.lifetime
        for _ in 0..<2 {
            guard let (status, xml) = soapRaw(svc, UPnPIGD.addPortMapping(service: svc.type, externalPort: ext, internalPort: port, client: local, lease: lease)) else { return .failed }
            if status == 200 { return .ok }
            switch UPnPIGD.errorCode(in: xml) {
            case 718?: return .conflict                 // ConflictInMappingEntry
            case 725? where lease != 0: lease = 0       // OnlyPermanentLeasesSupported: deleted at session end
            default: return .failed
            }
        }
        return .failed
    }

    private func discoverUPnP(_ gw: String, _ local: String) -> UPnPIGD.Service? {
        guard let fd = LANSocket.udp(bindTo: local) else { return nil }
        defer { close(fd) }
        var ifaddr = in_addr()
        if inet_pton(AF_INET, local, &ifaddr) == 1 {
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &ifaddr, socklen_t(MemoryLayout<in_addr>.size))
        }
        for st in UPnPIGD.searchTargets { LANSocket.send(fd, UPnPIGD.search(st), to: config.ssdp.address, config.ssdp.port) }
        let deadline = Date().addingTimeInterval(config.ssdpWait)
        var tried = Set<URL>()
        while let r = LANSocket.receive(fd, until: deadline) {
            // Only the default gateway's own answer counts: another device on the LAN
            // can't redirect the mapping.
            guard r.from == gw, let text = String(data: r.data, encoding: .utf8),
                  let loc = UPnPIGD.location(fromSSDP: text), loc.host == gw, tried.insert(loc).inserted,
                  let desc = httpGet(loc),
                  let svc = UPnPIGD.connectionService(fromDescription: desc, base: loc),
                  svc.controlURL.host == gw, svc.controlURL.scheme == "http" else { continue }
            return svc
        }
        return nil
    }

    // MARK: - Refresh and delete

    private func scheduleRefresh() {
        guard refreshTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        let every = max(30, TimeInterval(config.lifetime) / 2)
        t.schedule(deadline: .now() + every, repeating: every)
        t.setEventHandler { [weak self] in self?.refresh() }
        t.resume()
        refreshTimer = t
    }

    private func refresh() {
        for (port, a) in active {
            let m = a.mapping
            let ok: Bool
            switch m.method {
            case .pcp: ok = pcp(a.gateway, a.localIP, port, m.externalPort, config.lifetime, a.nonce)?.externalPort == m.externalPort
            case .natpmp: ok = natpmp(a.gateway, a.localIP, port, m.externalPort, config.lifetime)?.externalPort == m.externalPort
            case .upnp: ok = a.upnp.map { addUPnP($0, m.externalPort, port, a.localIP) == .ok } ?? false
            }
            if !ok { log.info("refreshing the router mapping for port \(port) failed") }
        }
    }

    private func delete(_ a: Active) {
        let m = a.mapping
        switch m.method {
        case .pcp: _ = pcp(a.gateway, a.localIP, m.internalPort, 0, 0, a.nonce)
        case .natpmp: _ = natpmp(a.gateway, a.localIP, m.internalPort, 0, 0)
        case .upnp: if let s = a.upnp { _ = soapRaw(s, UPnPIGD.deletePortMapping(service: s.type, externalPort: m.externalPort)) }
        }
    }

    // MARK: - HTTP

    private func httpGet(_ url: URL) -> Data? {
        guard let host = url.host else { return nil }
        let port = UInt16(url.port ?? 80)
        let path = url.path.isEmpty ? "/" : url.path + (url.query.map { "?\($0)" } ?? "")
        let req = "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\n\r\n"
        guard let raw = LANSocket.http(host: host, port: port, request: Data(req.utf8), timeout: config.httpTimeout),
              let r = HTTPResponse.parse(raw), r.status == 200 else { return nil }
        return r.body
    }

    private func soap(_ svc: UPnPIGD.Service, _ call: (body: Data, soapAction: String)) -> String? {
        guard let (status, xml) = soapRaw(svc, call), status == 200 else { return nil }
        return xml
    }

    private func soapRaw(_ svc: UPnPIGD.Service, _ call: (body: Data, soapAction: String)) -> (Int, String)? {
        let url = svc.controlURL
        guard let host = url.host else { return nil }
        let port = UInt16(url.port ?? 80)
        let path = url.path.isEmpty ? "/" : url.path + (url.query.map { "?\($0)" } ?? "")
        var req = Data("POST \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nContent-Type: text/xml; charset=\"utf-8\"\r\nSOAPAction: \(call.soapAction)\r\nContent-Length: \(call.body.count)\r\nConnection: close\r\n\r\n".utf8)
        req.append(call.body)
        guard let raw = LANSocket.http(host: host, port: port, request: req, timeout: config.httpTimeout),
              let r = HTTPResponse.parse(raw) else { return nil }
        return (r.status, String(data: r.body, encoding: .utf8) ?? "")
    }

    // MARK: - System network

    /// The default IPv4 router and this Mac's IPv4 addresses on the primary interface.
    public static let systemNetwork: @Sendable () -> Network? = {
        guard let dict = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let router = dict["Router"] as? String, IPAddressKind.isLocal(router), !router.contains(":"),
              let iface = dict["PrimaryInterface"] as? String else { return nil }
        var addrs: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
                  String(cString: p.pointee.ifa_name) == iface else { continue }
            let a = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            addrs.append(LANSocket.ipString(a))
        }
        return addrs.isEmpty ? nil : Network(gateway: router, localAddresses: addrs)
    }
}
