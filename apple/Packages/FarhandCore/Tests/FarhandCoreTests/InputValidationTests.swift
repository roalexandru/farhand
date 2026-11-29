import Foundation
@preconcurrency import WebRTC
import XCTest
@testable import FarhandCore

/// Security review F-15 / F-29: peer-supplied values are range-checked before
/// they reach CGEvent or libwebrtc, and nothing traps.
final class ChannelValidatorTests: XCTestCase {
    func testNonFiniteScrollIsDroppedAndHugeDeltasAreClamped() {
        XCTAssertNil(ChannelValidator.validate(Channel.scroll(dx: .nan, dy: 1, phase: .changed)))
        XCTAssertNil(ChannelValidator.validate(Channel.scroll(dx: 0, dy: .infinity, phase: .changed)))
        let big = ChannelValidator.validate(Channel.scroll(dx: -1e30, dy: 3e9, phase: .changed))
        XCTAssertEqual(big?.scroll.dx, -ChannelLimits.maxScrollDelta)
        XCTAssertEqual(big?.scroll.dy, ChannelLimits.maxScrollDelta)
        var s = Channel.scroll(dx: 0, dy: 1, phase: .changed)
        s.scroll.phase = .UNRECOGNIZED(-7)
        XCTAssertNil(ChannelValidator.validate(s))
    }

    func testUnknownButtonDroppedAndClickCountClamped() {
        var b = Channel.button(.left, down: true, x: 0.5, y: 0.5)
        b.pointerButton.button = .UNRECOGNIZED(-1)
        XCTAssertNil(ChannelValidator.validate(b), "negative UNRECOGNIZED button must not reach UInt32(_:)")
        XCTAssertEqual(ChannelValidator.validate(Channel.button(.right, down: true, x: 0, y: 0, clickCount: 0))?.pointerButton.clickCount, 1)
        XCTAssertEqual(ChannelValidator.validate(Channel.button(.right, down: true, x: 0, y: 0, clickCount: .max))?.pointerButton.clickCount, 3)
        var nanButton = Channel.button(.left, down: true, x: 0, y: 0)
        nanButton.pointerButton.x = .nan // the builder clamps; a hostile peer doesn't
        XCTAssertNil(ChannelValidator.validate(nanButton))
        var m = Channel.move(seq: 1, x: 0, y: 0)
        m.pointerMove.x = .nan
        XCTAssertNil(ChannelValidator.validate(m))
    }

    func testTextIsTruncatedOnCharacterBoundaryAndClipboardCapped() {
        let long = String(repeating: "a", count: ChannelLimits.maxTextUTF16 - 1) + "👋👋"
        let t = ChannelValidator.validate(Channel.text(long))?.text.text
        XCTAssertEqual(t?.utf16.count, ChannelLimits.maxTextUTF16 - 1, "never splits the surrogate pair")
        XCTAssertNil(ChannelValidator.validate(Channel.text("")))
        XCTAssertEqual(ChannelValidator.validate(Channel.text("héllo"))?.text.text, "héllo")
        XCTAssertNil(ChannelValidator.validate(Channel.clipboard(String(repeating: "x", count: ChannelLimits.maxClipboardUTF8 + 1))))
        // The limit is in UTF-8 bytes: 100k "€" is 300 KB on the wire.
        XCTAssertNil(ChannelValidator.validate(Channel.clipboard(String(repeating: "€", count: 100_000))))
        XCTAssertNotNil(ChannelValidator.validate(Channel.clipboard(String(repeating: "€", count: 80_000))))
        XCTAssertNotNil(ChannelValidator.validate(Channel.clipboard("ok")))
    }

    func testKeyModifiersMasked() {
        XCTAssertEqual(ChannelValidator.validate(Channel.key(usage: 4, down: true, modifiers: 0xFFFF_FF02))?.key.modifiers, 0x02)
    }

    func testMLineIndexNeverTraps() {
        XCTAssertEqual(ChannelValidator.mLineIndex(0), 0)
        XCTAssertEqual(ChannelValidator.mLineIndex(1), 1)
        XCTAssertNil(ChannelValidator.mLineIndex(UInt32(Int32.max) + 1))
        XCTAssertNil(ChannelValidator.mLineIndex(.max))
        XCTAssertNil(ChannelValidator.mLineIndex(ChannelLimits.maxMLineIndex + 1))
    }

    func testPeerSessionDropsHostileCandidates() {
        let ps = PeerSession(role: .host, ice: IceConfig(servers: [], forceRelay: false), queue: DispatchQueue(label: "t"), delegate: nil)
        defer { ps.close() }
        var c = FHIceCandidate()
        c.candidate = "candidate:1 1 udp 2122260223 127.0.0.1 50000 typ host"
        c.sdpMlineIndex = .max            // used to trap in Int32(_:)
        ps.addRemoteCandidate(c)
        c.sdpMlineIndex = 0
        c.candidate = String(repeating: "x", count: ChannelLimits.maxCandidateLength + 1)
        ps.addRemoteCandidate(c)
        ps.queue.sync {}
    }

    /// Only the first fh-u / fh-r opened by the client is accepted on the host; clients accept none.
    func testOnlyExpectedDataChannelsAreAccepted() {
        let factory = WebRTCEngine.factory
        let pc = factory.peerConnection(with: RTCConfiguration(), constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil), delegate: nil)
        defer { pc?.close() }
        func channel(_ label: String) -> RTCDataChannel { pc!.dataChannel(forLabel: label, configuration: RTCDataChannelConfiguration())! }
        let host = PeerSession(role: .host, ice: IceConfig(servers: [], forceRelay: false), queue: DispatchQueue(label: "h"), delegate: nil)
        defer { host.close() }
        XCTAssertFalse(host.acceptRemoteChannel(channel("evil")))
        XCTAssertTrue(host.acceptRemoteChannel(channel(ChannelLabel.reliable)))
        XCTAssertFalse(host.acceptRemoteChannel(channel(ChannelLabel.reliable)), "a second fh-r must not replace the first")
        XCTAssertTrue(host.acceptRemoteChannel(channel(ChannelLabel.unreliable)))
        XCTAssertFalse(host.acceptRemoteChannel(channel(ChannelLabel.unreliable)))
        let client = PeerSession(role: .client, ice: IceConfig(servers: [], forceRelay: false), queue: DispatchQueue(label: "c"), delegate: nil)
        defer { client.close() }
        XCTAssertFalse(client.acceptRemoteChannel(channel(ChannelLabel.reliable)))
    }
}

/// Security review F-03: peer-chosen names can't spoof the confirmation UI.
final class PeerNameTests: XCTestCase {
    func testStripsControlAndBidiCharacters() {
        XCTAssertEqual(PeerName.sanitize("Alex's\niPhone\t"), "Alex's iPhone")
        XCTAssertEqual(PeerName.sanitize("evil\u{202E}enohPi"), "evilenohPi", "RTL override removed")
        XCTAssertEqual(PeerName.sanitize("a\u{200B}b\u{0007}c"), "ab c", "zero-width removed, control becomes a space")
        XCTAssertEqual(PeerName.sanitize("  spaced    out  "), "spaced out")
    }

    func testEmptyAndLongNames() {
        XCTAssertEqual(PeerName.sanitize(""), PeerName.fallback)
        XCTAssertEqual(PeerName.sanitize("\u{202E}\u{200B}\n"), PeerName.fallback)
        let long = PeerName.sanitize(String(repeating: "x", count: 500))
        XCTAssertEqual(long.count, PeerName.maxLength)
        XCTAssertTrue(long.hasSuffix("…"))
        let zalgo = "a" + String(repeating: "\u{0301}", count: 50) + "b"
        XCTAssertEqual(PeerName.sanitize(zalgo), "b")
    }

    func testKeepsOrdinaryUnicode() {
        XCTAssertEqual(PeerName.sanitize("Jürgen’s iPad 👨‍👩‍👧"), "Jürgen’s iPad 👨‍👩‍👧")
    }

    func testFingerprintAndPlatform() {
        XCTAssertEqual(PendingPairing.fingerprint(deviceID: "0123456789abcdef0123456789abcdef"), "0123 4567 89AB CDEF")
        XCTAssertEqual(PendingPairing.platformName(.ios), "iPhone or iPad")
        XCTAssertEqual(PendingPairing.platformName(.UNRECOGNIZED(99)), "Unknown device type")
    }

    func testCodesMatch() {
        XCTAssertTrue(HostService.codesMatch("123 456", "123456"))
        XCTAssertTrue(HostService.codesMatch("123-456", "123456"))
        XCTAssertFalse(HostService.codesMatch("123457", "123456"))
        XCTAssertFalse(HostService.codesMatch("", "123456"))
        XCTAssertFalse(HostService.codesMatch("1234567", "123456"))
        XCTAssertFalse(HostService.codesMatch("", ""))
    }
}

/// F-29: peer-supplied quality limits are bounded before they reach the encoder.
final class QualityClampTests: XCTestCase {
    func testRequestedBitrateAndFpsAreBounded() {
        var q = FHVideoQuality()
        q.preset = .high
        q.maxBitrateKbps = .max
        q.maxFps = .max
        let p = QualityProfile.resolve(q, nativeWidth: 3024, clientIsPhone: false)
        XCTAssertEqual(p.maxBitrateBps, Int(QualityProfile.maxBitrateKbps) * 1000)
        XCTAssertEqual(p.fps, 60)
    }

    func testModestRequestIsHonoured() {
        var q = FHVideoQuality()
        q.preset = .balanced
        q.maxBitrateKbps = 3_000
        q.maxFps = 24
        let p = QualityProfile.resolve(q, nativeWidth: 1920, clientIsPhone: true)
        XCTAssertEqual(p.maxBitrateBps, 3_000_000)
        XCTAssertEqual(p.fps, 24)
    }
}
