import Darwin
import FarhandCore
@testable import FarhandHost
import Foundation
import XCTest

final class PortMappingWireTests: XCTestCase {
    func testPCPRequestLayout() throws {
        let nonce = [UInt8](1...12)
        let d = [UInt8](try XCTUnwrap(PCP.mapUDPRequest(clientIP: "192.168.50.129", internalPort: 50000, suggestedExternal: 50000, lifetime: 3600, nonce: nonce)))
        XCTAssertEqual(d.count, 60)
        XCTAssertEqual(Array(d[0..<4]), [2, 1, 0, 0])
        XCTAssertEqual(d.be32(4), 3600)
        XCTAssertEqual(Array(d[8..<24]), [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 168, 50, 129])
        XCTAssertEqual(Array(d[24..<36]), nonce)
        XCTAssertEqual(d[36], 17)
        XCTAssertEqual(d.be16(40), 50000)
        XCTAssertEqual(d.be16(42), 50000)
        XCTAssertNil(PCP.mapUDPRequest(clientIP: "fe80::1", internalPort: 1, suggestedExternal: 1, lifetime: 1, nonce: nonce))
    }

    func testPCPResponseParse() {
        let nonce = [UInt8](repeating: 7, count: 12)
        let r = FakeRouter.pcpResponse(nonce: nonce, result: 0, lifetime: 3600, port: 50001, ip: "203.0.113.9")
        XCTAssertEqual(PCP.parseMap(r, nonce: nonce), PCP.MapResponse(result: 0, lifetime: 3600, externalPort: 50001, externalIP: "203.0.113.9"))
        XCTAssertNil(PCP.parseMap(r, nonce: [UInt8](repeating: 8, count: 12)), "another request's answer")
        XCTAssertTrue(PCP.isUnsupportedVersion(Data([0, 129, 0, 1])))
    }

    func testNATPMPParse() {
        XCTAssertEqual(NATPMP.parseExternalAddress(Data([0, 128, 0, 0, 0, 0, 0, 1, 203, 0, 113, 9])), "203.0.113.9")
        XCTAssertNil(NATPMP.parseExternalAddress(Data([0, 128, 0, 3, 0, 0, 0, 1, 203, 0, 113, 9])), "error result")
        XCTAssertEqual(NATPMP.parseMapUDP(Data([0, 129, 0, 0, 0, 0, 0, 1, 0xc3, 0x50, 0xc3, 0x51, 0, 0, 0x0e, 0x10])),
                       NATPMP.MapResponse(internalPort: 50000, externalPort: 50001, lifetime: 3600))
        XCTAssertEqual([UInt8](NATPMP.mapUDPRequest(internalPort: 50000, suggestedExternal: 0, lifetime: 0)), [0, 1, 0, 0, 0xc3, 0x50, 0, 0, 0, 0, 0, 0])
    }

    func testSSDPLocation() {
        let ok = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=120\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\nLocation: http://192.168.50.1:5000/rootDesc.xml\r\n\r\n"
        XCTAssertEqual(UPnPIGD.location(fromSSDP: ok)?.absoluteString, "http://192.168.50.1:5000/rootDesc.xml")
        let printer = "HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:Printer:1\r\nLOCATION: http://192.168.50.7/d.xml\r\n\r\n"
        XCTAssertNil(UPnPIGD.location(fromSSDP: printer))
    }

    func testDescriptionPicksWANConnection() throws {
        let xml = FakeRouter.description(control: "/ctl/IPConn")
        let base = URL(string: "http://192.168.50.1:5000/rootDesc.xml")!
        let s = try XCTUnwrap(UPnPIGD.connectionService(fromDescription: Data(xml.utf8), base: base))
        XCTAssertEqual(s.type, "urn:schemas-upnp-org:service:WANIPConnection:1")
        XCTAssertEqual(s.controlURL.absoluteString, "http://192.168.50.1:5000/ctl/IPConn")
    }

    func testSOAPValuesAndFaults() {
        let ok = "<s:Envelope><s:Body><u:GetExternalIPAddressResponse><NewExternalIPAddress>82.76.116.165</NewExternalIPAddress></u:GetExternalIPAddressResponse></s:Body></s:Envelope>"
        XCTAssertEqual(UPnPIGD.value("NewExternalIPAddress", in: ok), "82.76.116.165")
        let fault = "<s:Fault><detail><UPnPError xmlns=\"urn:schemas-upnp-org:control-1-0\"><errorCode>718</errorCode></UPnPError></detail></s:Fault>"
        XCTAssertEqual(UPnPIGD.errorCode(in: fault), 718)
        let call = UPnPIGD.addPortMapping(service: "urn:schemas-upnp-org:service:WANIPConnection:1", externalPort: 50000, internalPort: 50000, client: "192.168.50.129", lease: 3600)
        XCTAssertEqual(call.soapAction, "\"urn:schemas-upnp-org:service:WANIPConnection:1#AddPortMapping\"")
        let body = String(decoding: call.body, as: UTF8.self)
        XCTAssertTrue(body.contains("<NewInternalClient>192.168.50.129</NewInternalClient>"))
        XCTAssertTrue(body.contains("<NewProtocol>UDP</NewProtocol>"))
    }

    func testHTTPResponseChunked() throws {
        let raw = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".utf8)
        let r = try XCTUnwrap(HTTPResponse.parse(raw))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(String(decoding: r.body, as: UTF8.self), "hello world")
        XCTAssertTrue(HTTPResponse.isComplete(raw))
        XCTAssertFalse(HTTPResponse.isComplete(raw.prefix(raw.count - 7)))
        let fixed = Data("HTTP/1.1 500 Internal Server Error\r\nContent-Length: 3\r\n\r\nabcdef".utf8)
        XCTAssertEqual(HTTPResponse.parse(fixed)?.status, 500)
        XCTAssertEqual(HTTPResponse.parse(fixed)?.body, Data("abc".utf8))
    }
}

/// End to end against fake routers on 127.0.0.1.
final class RouterPortMapperTests: XCTestCase {
    private func mapper(_ router: FakeRouter, ssdpPort: UInt16 = 9) -> RouterPortMapper {
        var c = RouterPortMapper.Config(network: { .init(gateway: "127.0.0.1", localAddresses: ["127.0.0.1"]) })
        c.pcpPort = router.udpPort
        c.ssdp = ("127.0.0.1", router.ssdpPort ?? ssdpPort)
        c.waits = [0.1, 0.2]
        c.ssdpWait = 0.5
        c.httpTimeout = 1
        return RouterPortMapper(config: c)
    }

    func testPCPMapsAndReleases() async throws {
        let router = try FakeRouter(mode: .pcp(externalIP: "203.0.113.9"))
        let m = mapper(router)
        let r = await m.map(udpPort: 50000, localIP: "127.0.0.1")
        XCTAssertEqual(r, PortMapping(externalIP: "203.0.113.9", externalPort: 50000, internalPort: 50000, method: .pcp))
        let again = await m.map(udpPort: 50000, localIP: "127.0.0.1")
        XCTAssertEqual(again, r, "cached while the session runs")
        XCTAssertEqual(router.pcpLifetimes, [3600])
        m.releaseAll()
        try await router.waitFor { $0.pcpLifetimes == [3600, 0] }
    }

    func testNATPMPWhenPCPUnsupported() async throws {
        let router = try FakeRouter(mode: .natpmp(externalIP: "203.0.113.9"))
        let r = await mapper(router).map(udpPort: 50000, localIP: "127.0.0.1")
        XCTAssertEqual(r, PortMapping(externalIP: "203.0.113.9", externalPort: 50000, internalPort: 50000, method: .natpmp))
    }

    func testUPnPWithConflictRetry() async throws {
        let router = try FakeRouter(mode: .upnp(externalIP: "203.0.113.9", conflicts: 1))
        let m = mapper(router)
        let mapped = await m.map(udpPort: 50000, localIP: "127.0.0.1")
        let r = try XCTUnwrap(mapped)
        XCTAssertEqual(r.method, .upnp)
        XCTAssertEqual(r.externalIP, "203.0.113.9")
        XCTAssertNotEqual(r.externalPort, 50000, "the first port was taken (718), so it picked another")
        m.releaseAll()
        try await router.waitFor { $0.soapActions.last == "DeletePortMapping" }
    }

    func testDoubleNATIsRejectedAndCleanedUp() async throws {
        let router = try FakeRouter(mode: .pcp(externalIP: "100.64.3.4"))
        let r = await mapper(router).map(udpPort: 50000, localIP: "127.0.0.1")
        XCTAssertNil(r)
        XCTAssertEqual(router.pcpLifetimes, [3600, 0], "the useless mapping is deleted at once")
    }

    func testSilentRouterGivesUpAndIsNotAskedAgain() async throws {
        let router = try FakeRouter(mode: .silent)
        let m = mapper(router)
        let start = Date()
        let r = await m.map(udpPort: 50000, localIP: "127.0.0.1")
        XCTAssertNil(r)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        let before = router.packets
        _ = await m.map(udpPort: 50002, localIP: "127.0.0.1")
        XCTAssertEqual(router.packets, before, "negative cache: no new requests")
    }

    func testRefusesAddressNotOnRouterNetwork() async throws {
        let router = try FakeRouter(mode: .pcp(externalIP: "203.0.113.9"))
        let r = await mapper(router).map(udpPort: 50000, localIP: "10.9.8.7")
        XCTAssertNil(r)
        XCTAssertEqual(router.packets, 0)
    }
}

/// A pretend home router: PCP/NAT-PMP on UDP, SSDP on UDP and a UPnP control server on TCP.
final class FakeRouter: @unchecked Sendable {
    enum Mode { case pcp(externalIP: String), natpmp(externalIP: String), upnp(externalIP: String, conflicts: Int), silent }

    let mode: Mode
    let udpPort: UInt16
    private(set) var ssdpPort: UInt16?
    private var httpPort: UInt16 = 0
    private let lock = NSLock()
    private var _pcp: [UInt32] = []
    private var _soap: [String] = []
    private var _packets = 0
    private var conflictsLeft = 0
    private var fds: [Int32] = []

    var pcpLifetimes: [UInt32] { lock.withLock { _pcp } }
    var soapActions: [String] { lock.withLock { _soap } }
    var packets: Int { lock.withLock { _packets } }

    init(mode: Mode) throws {
        self.mode = mode
        let (fd, port) = try Self.bind(SOCK_DGRAM)
        udpPort = port
        fds.append(fd)
        Thread.detachNewThread { [self] in serveUDP(fd) { self.answerPCP($0) } }
        if case .upnp(_, let conflicts) = mode {
            conflictsLeft = conflicts
            let (sfd, sport) = try Self.bind(SOCK_DGRAM)
            let (tfd, tport) = try Self.bind(SOCK_STREAM)
            listen(tfd, 8)
            ssdpPort = sport
            httpPort = tport
            fds += [sfd, tfd]
            Thread.detachNewThread { [self] in serveUDP(sfd) { _ in
                Data("HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\nLOCATION: http://127.0.0.1:\(self.httpPort)/rootDesc.xml\r\n\r\n".utf8)
            } }
            Thread.detachNewThread { [self] in serveHTTP(tfd) }
        }
    }

    deinit { fds.forEach { close($0) } }

    func waitFor(_ cond: (FakeRouter) -> Bool, timeout: TimeInterval = 3) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !cond(self) {
            guard Date() < end else { return XCTFail("fake router never saw the expected request") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func answerPCP(_ d: Data) -> Data? {
        lock.withLock { _packets += 1 }
        let b = [UInt8](d)
        switch mode {
        case .silent, .upnp: return nil
        case .natpmp(let ip):
            if b.first == 2 { return Data([0, 0x80 | b[1], 0, 1]) }           // "unsupported version"
            if b.count == 2, b[1] == 0 { return Data([0, 128, 0, 0, 0, 0, 0, 1] + Self.quad(ip)) }
            guard b.count == 12, b[1] == 1 else { return nil }
            return Data([0, 129, 0, 0, 0, 0, 0, 1, b[4], b[5], b[4], b[5], b[8], b[9], b[10], b[11]])
        case .pcp(let ip):
            guard b.count == 60, b[0] == 2 else { return nil }
            let life = b.be32(4)
            lock.withLock { _pcp.append(life) }
            return Self.pcpResponse(nonce: Array(b[24..<36]), result: 0, lifetime: life, port: b.be16(40), ip: ip)
        }
    }

    static func pcpResponse(nonce: [UInt8], result: UInt8, lifetime: UInt32, port: UInt16, ip: String) -> Data {
        var d = Data([2, 0x81, 0, result])
        d.appendBE(lifetime)
        d.append(contentsOf: [UInt8](repeating: 0, count: 16))  // epoch + reserved
        d.append(contentsOf: nonce)
        d.append(contentsOf: [17, 0, 0, 0])
        d.appendBE(port); d.appendBE(port)
        d.append(contentsOf: [UInt8](repeating: 0, count: 10) + [0xff, 0xff] + quad(ip))
        return d
    }

    static func description(control: String) -> String {
        """
        <?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>
        <deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType>
        <serviceList><service><serviceType>urn:schemas-upnp-org:service:Layer3Forwarding:1</serviceType><controlURL>/ctl/L3F</controlURL></service></serviceList>
        <deviceList><device><deviceList><device><serviceList>
        <service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType><controlURL>\(control)</controlURL></service>
        </serviceList></device></deviceList></device></deviceList></device></root>
        """
    }

    private func soapResponse(_ request: String) -> String {
        guard case .upnp(let ip, _) = mode else { return "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n" }
        if request.hasPrefix("GET") {
            let body = Self.description(control: "/ctl/IPConn")
            return "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        }
        let action = request.components(separatedBy: "#").dropFirst().first?.components(separatedBy: "\"").first ?? ""
        lock.withLock { _soap.append(action) }
        var body = "<s:Envelope><s:Body><u:\(action)Response><NewExternalIPAddress>\(ip)</NewExternalIPAddress></u:\(action)Response></s:Body></s:Envelope>"
        var status = "200 OK"
        if action == "AddPortMapping", lock.withLock({ () -> Bool in
            guard conflictsLeft > 0 else { return false }
            conflictsLeft -= 1
            return true
        }) {
            status = "500 Internal Server Error"
            body = "<s:Envelope><s:Body><s:Fault><detail><UPnPError><errorCode>718</errorCode></UPnPError></detail></s:Fault></s:Body></s:Envelope>"
        }
        // Chunked, like many routers.
        let hex = String(body.utf8.count, radix: 16)
        return "HTTP/1.1 \(status)\r\nTransfer-Encoding: chunked\r\n\r\n\(hex)\r\n\(body)\r\n0\r\n\r\n"
    }

    private func serveUDP(_ fd: Int32, _ answer: (Data) -> Data?) {
        var buf = [UInt8](repeating: 0, count: 2048)
        while true {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { return }
            guard let reply = answer(Data(buf[0..<n])) else { continue }
            _ = reply.withUnsafeBytes { r in
                withUnsafePointer(to: &from) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, r.baseAddress, r.count, 0, $0, len) }
                }
            }
        }
    }

    private func serveHTTP(_ fd: Int32) {
        while true {
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var req = Data()
            var buf = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = recv(c, &buf, buf.count, 0)
                guard n > 0 else { break }
                req.append(contentsOf: buf[0..<n])
                if let s = String(data: req, encoding: .utf8), let h = s.range(of: "\r\n\r\n") {
                    let len = s.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                        .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                    if s.utf8.distance(from: h.upperBound, to: s.endIndex) >= len { break }
                }
            }
            let resp = Data(soapResponse(String(decoding: req, as: UTF8.self)).utf8)
            _ = resp.withUnsafeBytes { send(c, $0.baseAddress, $0.count, 0) }
            close(c)
        }
    }

    private static func quad(_ ip: String) -> [UInt8] { ip.split(separator: ".").compactMap { UInt8($0) } }

    private static func bind(_ type: Int32) throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, type, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var a = LANSocket.address("127.0.0.1", 0)!
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0 else { throw POSIXError(.EADDRINUSE) }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return (fd, UInt16(bigEndian: a.sin_port))
    }
}

/// Asks this Mac's real router for a mapping and prints what happened. Skipped unless
/// FARHAND_MANUAL_ROUTER is set (docs/verification.md, "Router port mapping").
final class ManualRouterTests: XCTestCase {
    func testRealRouter() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FARHAND_MANUAL_ROUTER"] != nil, "set FARHAND_MANUAL_ROUTER to probe the real router")
        let net = try XCTUnwrap(RouterPortMapper.systemNetwork(), "no IPv4 default route")
        print("gateway \(net.gateway), this Mac \(net.localAddresses)")
        let m = RouterPortMapper()
        let start = Date()
        let r = await m.map(udpPort: 50999, localIP: net.localAddresses[0])
        print("mapping: \(r.map { "\($0.method.rawValue) \($0.externalIP):\($0.externalPort)" } ?? "none") after \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        m.releaseAll()
        try await Task.sleep(nanoseconds: 1_500_000_000)
    }
}
