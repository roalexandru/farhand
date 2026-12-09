import AppKit
import CoreGraphics
import FarhandCore
import XCTest
@testable import FarhandHost

// Host side of the second security review (S1, S2, S4, S5, S6, S7).

/// S2: everything the injector posts carries the mark Farhand's security UI looks for.
final class InjectedInputTests: XCTestCase {
    func testEveryInjectedEventIsMarked() {
        let sink = RecordingSink()
        let inj = InputInjector(sink: sink, displayBounds: CGRect(x: 0, y: 0, width: 1000, height: 800))
        let opts = FHSessionOptions()
        inj.handle(Channel.move(seq: 1, x: 0.2, y: 0.2), options: opts)
        inj.handle(Channel.button(.left, down: true, x: 0.2, y: 0.2), options: opts)
        inj.handle(Channel.move(seq: 2, x: 0.3, y: 0.3), options: opts)                // a drag
        inj.handle(Channel.button(.left, down: false, x: 0.3, y: 0.3), options: opts)
        inj.handle(Channel.button(.right, down: true, x: 0.3, y: 0.3), options: opts)
        inj.handle(Channel.scroll(dx: 0, dy: 12, phase: .changed), options: opts)
        inj.handle(Channel.key(usage: 0xE3, down: true, modifiers: 0x08), options: opts)  // ⌘
        inj.handle(Channel.key(usage: 0x04, down: true, modifiers: 0x08), options: opts)
        inj.handle(Channel.text("123456"), options: opts)                              // a pairing code
        inj.releaseAll()
        XCTAssertGreaterThan(sink.events.count, 12)
        let kinds = Set(sink.events.map(\.type))
        XCTAssertTrue(kinds.isSuperset(of: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                            .scrollWheel, .keyDown, .keyUp, .flagsChanged]))
        for e in sink.events { XCTAssertTrue(InjectedInput.isInjected(e), "unmarked \(e.type.rawValue)") }
    }

    /// The mark survives the trip into AppKit's event object, and events from a person
    /// (no mark) are let through.
    func testAppKitSeesTheMark() throws {
        let marked = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        InjectedInput.mark(marked)
        XCTAssertTrue(InjectedInput.isInjected(NSEvent(cgEvent: marked)))
        let local = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        XCTAssertFalse(InjectedInput.isInjected(local))
        XCTAssertFalse(InjectedInput.isInjected(NSEvent(cgEvent: local)))
        XCTAssertFalse(InjectedInput.isInjected(nil as NSEvent?))
    }
}

/// S4: the Unlock message is typed into the lock screen only.
final class UnlockTypingTests: XCTestCase {
    private func typed(_ events: [CGEvent]) -> String {
        var s = ""
        for e in events where e.type == .keyDown {
            var len = 0
            var buf = [UniChar](repeating: 0, count: 8)
            e.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &len, unicodeString: &buf)
            s += String(utf16CodeUnits: buf, count: len)
        }
        return s
    }

    func testNothingIsTypedUnlessTheScreenIsLocked() {
        let sink = RecordingSink()
        let inj = InputInjector(sink: sink)
        XCTAssertFalse(inj.typeUnlock(password: "hunter2", locked: { false }))
        XCTAssertTrue(sink.events.isEmpty, "the password must not reach an unlocked Mac")

        XCTAssertTrue(inj.typeUnlock(password: "pä5", locked: { true }))
        XCTAssertTrue(typed(sink.events).hasPrefix("pä5"))
        let returns = sink.events.filter { $0.getIntegerValueField(.keyboardEventKeycode) == 36 }
        XCTAssertEqual(returns.map(\.type), [.keyDown, .keyUp], "then Return")
        XCTAssertTrue(inj.heldKeysForTests.isEmpty)
        for e in sink.events { XCTAssertTrue(InjectedInput.isInjected(e)) }
    }

    /// Unlocked between the characters and Return (someone at the Mac): no Return follows.
    func testReturnIsNotPressedIfTheLockScreenWentAway() {
        let sink = RecordingSink()
        let inj = InputInjector(sink: sink)
        var asked = 0
        XCTAssertFalse(inj.typeUnlock(password: "ab", locked: { asked += 1; return asked == 1 }))
        XCTAssertEqual(asked, 2)
        XCTAssertFalse(sink.events.contains { $0.getIntegerValueField(.keyboardEventKeycode) == 36 })
    }

    /// The provider the host service calls uses the live lock state.
    func testCaptureMediaTypesUnlockOnlyWhileLocked() {
        let sink = RecordingSink()
        let media = ScreenCaptureMedia(injector: InputInjector(sink: sink))
        XCTAssertTrue(media.canTypeUnlock)
        media.lockState = { false }
        XCTAssertFalse(media.screenLocked)
        media.typeUnlock(password: "secret")
        XCTAssertTrue(sink.events.isEmpty)
        media.lockState = { true }
        XCTAssertTrue(media.screenLocked)
        media.typeUnlock(password: "secret")
        XCTAssertFalse(sink.events.isEmpty)
    }
}

/// S1: a FileRequest never hands out what a password manager marked private.
final class CopiedItemsPrivacyTests: XCTestCase {
    private var pb: NSPasteboard!
    override func setUp() { pb = NSPasteboard(name: .init("farhand-test-\(UUID().uuidString)")) }
    override func tearDown() { pb.releaseGlobally() }

    func testConcealedTransientAndGeneratedItemsAreNotHandedOut() throws {
        for marker in HostClipboard.privateTypes.sorted() {
            pb.clearContents()
            pb.declareTypes([.string, .init(marker)], owner: nil)
            pb.setString("correct horse battery staple", forType: .string)
            pb.setData(Data(), forType: .init(marker))
            guard case .nothing = HostFiles.items(on: pb) else { return XCTFail("\(marker) text was handed out") }

            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            pb.clearContents()
            pb.declareTypes([.tiff, .init(marker)], owner: nil)
            pb.setData(try XCTUnwrap(rep.tiffRepresentation), forType: .tiff)
            pb.setData(Data(), forType: .init(marker))
            guard case .nothing = HostFiles.items(on: pb) else { return XCTFail("\(marker) image was handed out") }
        }
        pb.clearContents()
        pb.setString("ordinary", forType: .string)
        guard case .text("ordinary") = HostFiles.items(on: pb) else { return XCTFail("ordinary text is still offered") }
    }

    func testClipboardProviderReadsItsSettingLive() {
        var on = true
        let c = HostClipboard(pasteboard: pb, isAllowed: { on })
        XCTAssertTrue(c.sharingAllowed)
        on = false
        XCTAssertFalse(c.sharingAllowed)
    }
}

/// S7: the four switches live in the protected store; the old defaults only migrate.
final class HostSettingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private var dir: URL!
    private let secrets = InMemoryKeyStore()
    private let counters = InMemoryStateCounters()

    override func setUp() {
        suite = "farhand-test-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func open() -> TrustStore { TrustStore.clients(in: dir, authenticator: StateAuthenticator(secrets: secrets, counters: counters)) }

    func testEverythingIsOnByDefaultAndTheStoreDecides() {
        let trust = open()
        for s in HostSetting.allCases { XCTAssertEqual(s.isOn(trust, defaults: defaults), s.onByDefault, s.rawValue) }
        XCTAssertTrue(HostSetting.clipboard.set(false, in: trust, defaults: defaults))
        XCTAssertFalse(HostSetting.clipboard.isOn(trust, defaults: defaults))
        XCTAssertTrue(HostSetting.fileTransfer.isOn(trust, defaults: defaults), "the others are untouched")
        XCTAssertFalse(HostSetting.clipboard.isOn(open(), defaults: defaults), "kept across a relaunch, in the signed file")
        XCTAssertEqual(Set(HostSetting.allCases.map(\.flag)).count, HostSetting.allCases.count)
    }

    /// The input lock starts off, is turned on only through the store, and no default
    /// (old or new) can turn it on or the privacy screen and restore off.
    func testSwitchesAddedLaterReadNoDefault() {
        let trust = open()
        XCTAssertFalse(HostSetting.privacyInputLock.isOn(trust, defaults: defaults))
        XCTAssertTrue(HostSetting.privacyScreen.isOn(trust, defaults: defaults))
        XCTAssertTrue(HostSetting.leaveAfterSession.isOn(trust, defaults: defaults))
        for s in [HostSetting.privacyInputLock, .privacyScreen, .leaveAfterSession] {
            defaults.set(!s.onByDefault, forKey: s.legacyDefaultsKey)
            XCTAssertEqual(s.isOn(trust, defaults: defaults), s.onByDefault, "\(s.rawValue) read a default")
        }
        XCTAssertTrue(HostSetting.privacyInputLock.set(true, in: trust, defaults: defaults))
        XCTAssertTrue(HostSetting.privacyInputLock.isOn(open(), defaults: defaults))
        XCTAssertTrue(HostSetting.leaveAfterSession.set(false, in: trust, defaults: defaults))
        XCTAssertFalse(HostSetting.leaveAfterSession.isOn(open(), defaults: defaults))
    }

    /// The attack from the review: `defaults write … host.allowFileTransfer -bool true`.
    func testWritingADefaultCannotTurnAFeatureOn() {
        let trust = open()
        for s in HostSetting.allCases { XCTAssertTrue(s.set(false, in: trust, defaults: defaults)) }
        for s in HostSetting.allCases { defaults.set(true, forKey: s.legacyDefaultsKey) }
        for s in HostSetting.allCases { XCTAssertFalse(s.isOn(trust, defaults: defaults), "\(s.rawValue) was opened by a default") }
        XCTAssertTrue(HostSetting.migrate(from: defaults, into: trust))
        for s in HostSetting.allCases { XCTAssertFalse(s.isOn(trust, defaults: defaults), "\(s.rawValue) was opened by the migration") }
    }

    /// An install up to 0.1.10: what the owner had turned off stays off, the rest stays on,
    /// and the old defaults are gone afterwards.
    func testMigrationKeepsTheOwnersChoicesOnce() {
        defaults.set(false, forKey: HostSetting.fileTransfer.legacyDefaultsKey)
        defaults.set(true, forKey: HostSetting.clipboard.legacyDefaultsKey)
        defaults.set(false, forKey: HostSetting.routerMapping.legacyDefaultsKey)
        let trust = open()
        // Before the migration ran, an owner's "off" already holds.
        XCTAssertFalse(HostSetting.fileTransfer.isOn(trust, defaults: defaults))
        XCTAssertTrue(HostSetting.migrate(from: defaults, into: trust))
        XCTAssertFalse(HostSetting.fileTransfer.isOn(trust, defaults: defaults))
        XCTAssertFalse(HostSetting.routerMapping.isOn(trust, defaults: defaults))
        XCTAssertTrue(HostSetting.clipboard.isOn(trust, defaults: defaults))
        XCTAssertTrue(HostSetting.resolutionChange.isOn(trust, defaults: defaults))
        for s in HostSetting.allCases { XCTAssertNil(defaults.object(forKey: s.legacyDefaultsKey), "old default removed") }

        // After a relaunch the choices come from the signed file, and the migration is done:
        // the owner turns file transfer on again, and no default can turn it back off or on.
        let again = open()
        XCTAssertTrue(again.flag(HostSetting.migratedFlag))
        XCTAssertFalse(HostSetting.fileTransfer.isOn(again, defaults: defaults))
        XCTAssertTrue(HostSetting.fileTransfer.set(true, in: again, defaults: defaults))
        XCTAssertTrue(HostSetting.migrate(from: defaults, into: again))
        XCTAssertTrue(HostSetting.fileTransfer.isOn(again, defaults: defaults), "a second migration changes nothing")
    }

    /// If the store can't be written (locked keychain), the defaults are kept for the next
    /// launch and the owner's "off" still holds meanwhile.
    func testMigrationThatCannotBeSavedKeepsTheDefaults() {
        defaults.set(false, forKey: HostSetting.clipboard.legacyDefaultsKey)
        secrets.failure = .keychain(errSecInteractionNotAllowed)
        let trust = open()
        XCTAssertFalse(HostSetting.migrate(from: defaults, into: trust))
        XCTAssertNotNil(defaults.object(forKey: HostSetting.clipboard.legacyDefaultsKey))
        XCTAssertFalse(HostSetting.clipboard.isOn(trust, defaults: defaults))
        secrets.failure = nil
        XCTAssertTrue(HostSetting.migrate(from: defaults, into: open()))
        XCTAssertFalse(HostSetting.clipboard.isOn(open(), defaults: defaults))
    }
}

/// S5: a hostile router can't crash the app with its HTTP framing.
final class HostileRouterHTTPTests: XCTestCase {
    private func response(_ head: String, _ body: String = "") -> Data {
        Data("HTTP/1.1 200 OK\r\n\(head)\r\n\r\n\(body)".utf8)
    }

    func testHostileContentLength() {
        XCTAssertNil(HTTPResponse.parse(response("Content-Length: -1", "abc")), "negative: used to trap in prefix(_:)")
        XCTAssertNil(HTTPResponse.parse(response("Content-Length: -9223372036854775808", "abc")))
        XCTAssertNil(HTTPResponse.parse(response("Content-Length: 9223372036854775807", "abc")), "more than arrived")
        XCTAssertNil(HTTPResponse.parse(response("Content-Length: 99999999999999999999999", "abc")), "not a number that fits")
        XCTAssertNil(HTTPResponse.parse(response("Content-Length: abc", "abc")))
        XCTAssertEqual(HTTPResponse.parse(response("Content-Length: 0", "abc"))?.body, Data())
        XCTAssertEqual(HTTPResponse.parse(response("Content-Length: 2", "abc"))?.body, Data("ab".utf8))
        XCTAssertFalse(HTTPResponse.isComplete(response("Content-Length: -5", "abc")))
    }

    func testHostileChunkSizes() {
        for size in ["-1", "-5", "7fffffffffffffff", "7ffffffffffffffe", "-8000000000000000", "ffffffffffffffffff", "100001", "zz", ""] {
            let raw = Data("\(size)\r\nhello\r\n0\r\n\r\n".utf8)
            XCTAssertNil(HTTPResponse.dechunk(raw), "chunk size \(size)")
            XCTAssertNil(HTTPResponse.parse(response("Transfer-Encoding: chunked", "\(size)\r\nhello\r\n0\r\n\r\n")), "chunk size \(size)")
            XCTAssertFalse(HTTPResponse.isComplete(response("Transfer-Encoding: chunked", "\(size)\r\nhello\r\n0\r\n\r\n")))
        }
        XCTAssertNil(HTTPResponse.dechunk(Data("5\r\nhel".utf8)), "truncated")
        XCTAssertNil(HTTPResponse.dechunk(Data("5\r\nhello".utf8)), "no chunk terminator")
        XCTAssertNil(HTTPResponse.dechunk(Data()))
        XCTAssertEqual(HTTPResponse.dechunk(Data("5;ext=1\r\nhello\r\n0\r\n\r\n".utf8)), Data("hello".utf8))
    }

    func testChunkedBodyIsCapped() {
        let chunk = "80000\r\n" + String(repeating: "a", count: 0x80000) + "\r\n"   // 512 KiB each
        XCTAssertNotNil(HTTPResponse.dechunk(Data((chunk + chunk + "0\r\n\r\n").utf8)), "1 MiB is the most")
        XCTAssertNil(HTTPResponse.dechunk(Data((chunk + chunk + "1\r\na\r\n0\r\n\r\n").utf8)), "over the cap")
    }
}

/// S6: a NAT-PMP or PCP answer must be the answer to the request that was sent.
final class PortMappingAnswerTests: XCTestCase {
    private func natpmp(result: UInt8 = 0, epoch: UInt32 = 5, internal i: UInt16, external e: UInt16, lifetime: UInt32) -> Data {
        var d = Data([0, 129, 0, result])
        d.appendBE(epoch); d.appendBE(i); d.appendBE(e); d.appendBE(lifetime)
        return d
    }

    func testNATPMPAnswerMustMatchTheRequest() {
        let ok = natpmp(internal: 50000, external: 50001, lifetime: 3600)
        XCTAssertEqual(NATPMP.parseMapUDP(ok, internalPort: 50000, requestedLifetime: 3600)?.externalPort, 50001)
        XCTAssertNil(NATPMP.parseMapUDP(ok, internalPort: 50002, requestedLifetime: 3600), "an answer about another port")
        XCTAssertNil(NATPMP.parseMapUDP(natpmp(result: 2, internal: 50000, external: 50001, lifetime: 3600), internalPort: 50000, requestedLifetime: 3600), "refused")
        XCTAssertNil(NATPMP.parseMapUDP(natpmp(internal: 50000, external: 0, lifetime: 3600), internalPort: 50000, requestedLifetime: 3600), "no external port")
        XCTAssertNil(NATPMP.parseMapUDP(natpmp(internal: 50000, external: 50001, lifetime: 0), internalPort: 50000, requestedLifetime: 3600), "nothing granted")
        XCTAssertNil(NATPMP.parseMapUDP(natpmp(internal: 50000, external: 50001, lifetime: 4_000_000_000), internalPort: 50000, requestedLifetime: 3600), "absurd lease")
        var tcp = ok
        tcp[1] = 130   // the answer to a TCP map request
        XCTAssertNil(NATPMP.parseMapUDP(tcp, internalPort: 50000, requestedLifetime: 3600), "another opcode")
        XCTAssertFalse(NATPMP.isMapUDPResponse(tcp))
        XCTAssertTrue(NATPMP.isMapUDPResponse(natpmp(result: 3, internal: 0, external: 0, lifetime: 0)))
        // A delete is answered with lifetime 0.
        XCTAssertNotNil(NATPMP.parseMapUDP(natpmp(internal: 50000, external: 0, lifetime: 0), internalPort: 50000, requestedLifetime: 0))
        XCTAssertNil(NATPMP.parseMapUDP(ok, internalPort: 50000, requestedLifetime: 0))
        XCTAssertEqual(NATPMP.epoch(ok), 5)
        XCTAssertNil(NATPMP.epoch(natpmp(result: 1, internal: 0, external: 0, lifetime: 0)))
        XCTAssertNil(NATPMP.epoch(Data([0, 129])))
    }

    func testPCPAnswerMustCarryTheNonceAndThePort() {
        let nonce = [UInt8](1...12)
        let ok = FakeRouter.pcpResponse(nonce: nonce, result: 0, lifetime: 3600, port: 50000, ip: "203.0.113.9")
        XCTAssertNotNil(PCP.parseMap(ok, nonce: nonce, internalPort: 50000))
        XCTAssertNil(PCP.parseMap(ok, nonce: nonce, internalPort: 50001), "an answer about another port")
        XCTAssertNil(PCP.parseMap(ok, nonce: [UInt8](2...13), internalPort: 50000), "another nonce")
    }

    /// The exchange socket is connected to the router's port: a correct-looking answer sent
    /// from any other port (another process, or another device forging only the address)
    /// is never read, while the same bytes from the router's port are.
    func testAnswerFromAnotherPortIsNotAccepted() throws {
        func bound() throws -> (Int32, UInt16) {
            let fd = try XCTUnwrap(LANSocket.udp(bindTo: "127.0.0.1"))
            var a = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
            return (fd, UInt16(bigEndian: a.sin_port))
        }
        let answer = Data([0, 129, 0, 0, 0, 0, 0, 1, 0xc3, 0x50, 0xc3, 0x51, 0, 0, 0x0e, 0x10])
        let request = Data([0, 1, 0, 0, 0xc3, 0x50, 0, 0, 0, 0, 0x0e, 0x10])
        for answerFromRouter in [false, true] {
            let (router, routerPort) = try bound()
            let (impostor, _) = try bound()
            defer { close(router); close(impostor) }
            let answered = XCTestExpectation(description: "answer sent")
            Thread.detachNewThread {
                // The router hears the request and learns where it came from.
                var buf = [UInt8](repeating: 0, count: 64)
                var from = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(router, &buf, buf.count, 0, $0, &len) }
                }
                guard n > 0 else { return }
                let sender = answerFromRouter ? router : impostor
                _ = answer.withUnsafeBytes { r in
                    withUnsafePointer(to: &from) { p in
                        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(sender, r.baseAddress, r.count, 0, $0, len) }
                    }
                }
                answered.fulfill()
            }
            let got = LANSocket.exchange(request, with: "127.0.0.1", port: routerPort, bindTo: "127.0.0.1", waits: [0.5],
                                         accept: { $0 == answer })
            wait(for: [answered], timeout: 2)
            XCTAssertEqual(got, answerFromRouter ? answer : nil, answerFromRouter ? "the router's own answer" : "an answer from another port")
        }
    }
}
