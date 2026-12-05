@testable import FarhandCore
import XCTest

/// Which of the peer's ICE candidates reach WebRTC (security review F-44).
final class ICECandidateFilterTests: XCTestCase {
    private func ok(_ line: String) -> Bool { ICECandidateLine(line)?.isAcceptableRemote == true }

    func testLegitimateCandidatesAreKept() {
        for line in [
            "candidate:1467250027 1 udp 2122260223 192.168.50.129 52814 typ host generation 0 ufrag abcd network-id 1",
            "candidate:2 1 udp 2122262783 2a02:2f0b:430c::5 52815 typ host generation 0",
            "candidate:3 1 tcp 1518280447 192.168.50.129 9 typ host tcptype active generation 0",
            "candidate:4 1 udp 1686052607 82.76.116.165 52814 typ srflx raddr 192.168.50.129 rport 52814 generation 0",
            "candidate:5 1 udp 41885695 104.30.150.12 61234 typ relay raddr 0.0.0.0 rport 0 generation 0",
            "candidate:6 1 udp 2122194687 fe80::1c2a:3bff:fe4d:5e6f 50000 typ host generation 0",
            "candidate:7 1 udp 2122260223 10.0.0.7 50001 typ host",
            "candidate:8 1 udp 2122260223 100.64.3.4 50002 typ host",
            "candidate:9 1 udp 2122260223 169.254.10.20 50003 typ host",
            "candidate:10 1 udp 2122260223 fd12:3456:789a::1 50004 typ host",
            "candidate:11 1 udp 2113937151 3c0b4a52-6f2e-4a37-9c1d-0e1f2a3b4c5d.local 54321 typ host generation 0",
            "candidate:12 1 UDP 2122260223 ::ffff:192.168.1.20 50005 typ host",
            "a=candidate:13 1 udp 2122260223 172.20.10.2 50006 typ host",
        ] {
            XCTAssertTrue(ok(line), line)
        }
    }

    func testAddressesThatCantBeAPeerAreDropped() {
        for line in [
            "candidate:1 1 udp 2122260223 127.0.0.1 50000 typ host",
            "candidate:1 1 udp 2122260223 127.8.9.10 631 typ host",
            "candidate:1 1 udp 2122260223 ::1 50000 typ host",
            "candidate:1 1 udp 2122260223 0.0.0.0 50000 typ host",
            "candidate:1 1 udp 2122260223 0.1.2.3 50000 typ host",
            "candidate:1 1 udp 2122260223 :: 50000 typ host",
            "candidate:1 1 udp 2122260223 224.0.0.251 5353 typ host",
            "candidate:1 1 udp 2122260223 239.255.255.250 1900 typ host",
            "candidate:1 1 udp 2122260223 ff02::fb 5353 typ host",
            "candidate:1 1 udp 2122260223 255.255.255.255 50000 typ host",
            "candidate:1 1 udp 2122260223 240.0.0.1 50000 typ host",
            "candidate:1 1 udp 2122260223 ::ffff:127.0.0.1 50000 typ host",
            "candidate:1 1 udp 2122260223 ::ffff:224.0.0.1 50000 typ host",
            "candidate:1 1 udp 2122260223 ::127.0.0.1 50000 typ host",
            "candidate:1 1 udp 2122260223 192.168.1.20 0 typ host",
            "candidate:1 1 udp 2122260223 localhost 50000 typ host",
            "candidate:1 1 udp 2122260223 printer.example.com 50000 typ host",
            "candidate:1 1 udp 2122260223 a.b.local 50000 typ host",
            "candidate:1 1 udp 2122260223 .local 50000 typ host",
            "candidate:1 1 udp 2122260223 fe80::1%en0 50000 typ host",
            "candidate:1 1 udp 2122260223 192.168.1 50000 typ host",
            "candidate:1 1 udp 2122260223 0x7f.0.0.1 50000 typ host",
            "candidate:1 1 sctp 2122260223 192.168.1.20 50000 typ host",
        ] {
            XCTAssertFalse(ok(line), line)
        }
        XCTAssertFalse(ok("not a candidate"))
    }

    func testCandidatesWrittenIntoAnSDPAreFilteredToo() {
        let sdp = [
            "v=0", "m=video 9 UDP/TLS/RTP/SAVPF 96", "c=IN IP4 0.0.0.0",
            "a=candidate:1 1 udp 2122260223 192.168.1.20 50000 typ host",
            "a=candidate:2 1 udp 2122260223 127.0.0.1 631 typ host",
            "a=candidate:3 1 udp 2122260223 224.0.0.251 5353 typ host",
            "a=ice-ufrag:abcd", "",
        ]
        let out = ICECandidateLine.removingUnacceptableCandidates(fromSDP: sdp.joined(separator: "\r\n"))
        XCTAssertEqual(out, (sdp[0...3] + sdp[6...]).joined(separator: "\r\n"))
        let plain = "v=0\r\na=ice-ufrag:abcd\r\n"
        XCTAssertEqual(ICECandidateLine.removingUnacceptableCandidates(fromSDP: plain), plain, "an SDP without candidates is untouched")
    }

    func testPeerSessionTakesGoodAndDropsBadCandidatesWithoutTrapping() {
        let ps = PeerSession(role: .host, ice: IceConfig(servers: [], forceRelay: false), queue: DispatchQueue(label: "t"), delegate: nil)
        defer { ps.close() }
        var c = FHIceCandidate()
        for line in ["candidate:1 1 udp 2122260223 127.0.0.1 50000 typ host", "candidate:1 1 udp 2122260223 192.168.1.20 50000 typ host", "garbage"] {
            c.candidate = line
            ps.addRemoteCandidate(c)
        }
        ps.queue.sync {}
        XCTAssertEqual(ps.pendingCandidateCountForTests, 1)
    }
}
