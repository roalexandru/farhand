@testable import FarhandCore
import XCTest

final class ConnectionRouteTests: XCTestCase {
    func testRouteClassification() {
        func r(_ lt: String, _ rt: String, _ l: String, _ rm: String) -> SessionStats.Route {
            SessionStats.route(localType: lt, remoteType: rt, local: l, remote: rm)
        }
        XCTAssertEqual(r("host", "host", "192.168.50.129", "192.168.50.20"), .lan)
        XCTAssertEqual(r("host", "host", "fe80::1", "fe80::2"), .lan)
        XCTAssertEqual(r("host", "prflx", "2a02:2f0b:430c::1", "2a02:2f0b:1::9"), .ipv6)
        XCTAssertEqual(r("srflx", "srflx", "82.76.116.165", "188.27.1.2"), .internet)
        XCTAssertEqual(r("host", "relay", "192.168.50.129", "172.64.1.1"), .relay)
        XCTAssertEqual(r("relay", "host", "1.2.3.4", "192.168.1.2"), .relay)
        XCTAssertEqual(r("", "", "", ""), .unknown)
    }

    func testAddressKinds() {
        for a in ["10.0.0.1", "172.16.5.5", "172.31.255.1", "192.168.1.1", "127.0.0.1", "169.254.3.3", "100.64.0.1", "::1", "fe80::1", "fd12::1", "[fe80::1]"] {
            XCTAssertTrue(IPAddressKind.isLocal(a), a)
        }
        for a in ["82.76.116.165", "172.32.0.1", "100.128.0.1", "2a02:2f0b::1", "8.8.8.8"] {
            XCTAssertFalse(IPAddressKind.isLocal(a), a)
        }
        XCTAssertTrue(IPAddressKind.isPublicIPv4("82.76.116.165"))
        XCTAssertFalse(IPAddressKind.isPublicIPv4("100.64.3.4"))
        XCTAssertFalse(IPAddressKind.isPublicIPv4("2a02::1"))
    }

    func testCandidateLineParseAndMapped() throws {
        let host = try XCTUnwrap(ICECandidateLine("candidate:1467250027 1 udp 2122260223 192.168.50.129 52814 typ host generation 0 ufrag abcd network-id 1"))
        XCTAssertEqual(host.port, 52814)
        XCTAssertEqual(host.component, 1)
        XCTAssertTrue(host.isMappableHost)
        XCTAssertFalse(try XCTUnwrap(ICECandidateLine("candidate:2 1 udp 2122262783 2a02:2f0b:430c::5 52815 typ host generation 0")).isMappableHost)
        XCTAssertFalse(try XCTUnwrap(ICECandidateLine("candidate:3 1 tcp 1518280447 192.168.50.129 9 typ host tcptype active")).isMappableHost)
        XCTAssertFalse(try XCTUnwrap(ICECandidateLine("candidate:4 1 udp 1686052607 82.76.116.165 52814 typ srflx raddr 192.168.50.129 rport 52814")).isMappableHost)
        XCTAssertNil(ICECandidateLine("not a candidate"))

        let line = ICECandidateLine.mapped(from: host, PortMapping(externalIP: "82.76.116.165", externalPort: 50001, internalPort: 52814, method: .upnp))
        XCTAssertEqual(line, "candidate:fhupnp50001 1 udp 1694361855 82.76.116.165 50001 typ srflx raddr 192.168.50.129 rport 52814 generation 0")
        let parsed = try XCTUnwrap(ICECandidateLine(line))
        XCTAssertEqual(parsed.type, "srflx")
        XCTAssertLessThan(parsed.priority, host.priority, "host candidates are tried first")
        XCTAssertGreaterThan(parsed.priority, UInt32(2) << 24, "well above any relay candidate")
    }
}
