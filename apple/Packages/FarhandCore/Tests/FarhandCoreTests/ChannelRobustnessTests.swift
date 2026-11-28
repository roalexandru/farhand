import Foundation
@preconcurrency import WebRTC
import XCTest
@testable import FarhandCore

/// Found by the E2E probes against the real app in the test VM (docs/progress.md,
/// 2026-11-28): an oversized message closed the reliable channel, and a session that
/// recovered after the host restarted had no working input.
final class ChannelRobustnessTests: LoopbackHarness {
    func testFingerprintParsing() {
        let sdp = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\na=fingerprint:sha-256 AB:CD:EF\r\na=setup:actpass\r\n"
        XCTAssertEqual(PeerSession.dtlsFingerprint(sdp), "sha-256 ab:cd:ef")
        XCTAssertNil(PeerSession.dtlsFingerprint("v=0\r\n"))
    }

    func testHostRestartedOnlyWhenTheFingerprintChanges() {
        let a = "a=fingerprint:sha-256 AA:AA\r\n", b = "a=fingerprint:sha-256 BB:BB\r\n"
        XCTAssertTrue(ClientSession.hostRestarted(previousSDP: a, answerSDP: b))
        XCTAssertFalse(ClientSession.hostRestarted(previousSDP: a, answerSDP: a))
        XCTAssertFalse(ClientSession.hostRestarted(previousSDP: nil, answerSDP: b))
        XCTAssertFalse(ClientSession.hostRestarted(previousSDP: a, answerSDP: "v=0\r\n"))
    }

    func testOversizedMessagesAreNotSent() {
        XCTAssertNil(PeerSession.wireBytes(Channel.clipboard(String(repeating: "€", count: 100_000))))
        XCTAssertNotNil(PeerSession.wireBytes(Channel.clipboard(String(repeating: "a", count: ChannelLimits.maxClipboardUTF8))))
    }

    /// Before the fix, the 300 KB message closed `fh-r` and the key after it never arrived.
    func testOversizedMessageLeavesInputWorking() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live with channels") { rig.clientRec.phase == .live && rig.clientRec.channelsAreOpen }
        rig.client.send(Channel.clipboard(String(repeating: "€", count: 100_000)))
        let before = rig.media.inputCount
        rig.client.send(Channel.key(usage: 0x04, down: true, modifiers: 0))
        rig.client.send(Channel.key(usage: 0x04, down: false, modifiers: 0))
        waitUntil(3, "keys after the oversized message") { rig.media.inputCount >= before + 2 }
        rig.client.end()
    }

    /// Farhand restarts on the Mac (same identity, new process): the client's ICE restart
    /// reaches the new process, which answers from a new DTLS identity. The client must end
    /// up on a fresh connection whose input reaches the new host.
    func testHostRestartRecoversWithInput() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.counter.frames > 0 }

        // The "relaunched" host: same keys and trust, new HostService, new media.
        let hostPeer = rig.client.host
        let hostID = try XCTUnwrap(rig.hostIdentity)
        let host2 = HostService(identity: hostID, trust: rig.hostTrust,
                                transport: rig.room.endpoint(deviceID: hostPeer.deviceID, name: "Host"),
                                api: nil, hostName: "Host", iceProvider: { IceConfig(servers: [], forceRelay: false) })
        let media2 = FakeMedia()
        host2.media = media2
        host2.delegateQueue = DispatchQueue(label: "host2.delegate")
        host2.start() // replaces the old host's room connection
        rig.media.stopVideo()
        Thread.sleep(forTimeInterval: 0.3)

        rig.client.reconnect()
        waitUntil(10, "back to live") { rig.clientRec.phases.contains(.reconnecting) && rig.clientRec.phase == .live }
        waitUntil(5, "input reaches the new host") {
            rig.client.send(Channel.key(usage: 0x04, down: true, modifiers: 0))
            rig.client.send(Channel.key(usage: 0x04, down: false, modifiers: 0))
            Thread.sleep(forTimeInterval: 0.1)
            return media2.inputCount > 0
        }
        XCTAssertFalse(rig.clientRec.phases.contains { if case .ended = $0 { return true }; if case .failed = $0 { return true }; return false })
        rig.client.end()
        host2.stop()
    }
}
