import CryptoKit
import Foundation
import Security
import XCTest
@testable import FarhandCore

// Tests for the second security review (findings S1–S13, by number in each test's comment).

/// A raw room endpoint driven by the test: plays an old host, or a second device.
final class ScriptedPeer: SignalingTransportDelegate, @unchecked Sendable {
    let transport: SignalingTransport
    private let lock = NSLock()
    private var received: [FHSignalingFrame] = []
    var onFrame: ((FHSignalingFrame, SignalingTransport) -> Void)?

    init(_ transport: SignalingTransport) {
        self.transport = transport
        transport.transportDelegate = self
        transport.start()
    }

    var frames: [FHSignalingFrame] { lock.withLock { received } }
    func transport(_ transport: SignalingTransport, didChange state: SignalingState) {}
    func transport(_ transport: SignalingTransport, didReceive frame: FHSignalingFrame) {
        lock.withLock { received.append(frame) }
        onFrame?(frame, transport)
    }

    /// The signed bodies relayed to this endpoint (unverified: the test only reads them).
    var relayedBodies: [FHPeerMessageBody] {
        frames.compactMap { f -> FHPeerMessageBody? in
            guard case .relay(let r)? = f.kind, let env = try? FHSignedPeerMessage(serializedBytes: r.payload) else { return nil }
            return try? FHPeerMessageBody(serializedBytes: env.body)
        }
    }
}

// MARK: - S1: the clipboard setting covers every way the clipboard crosses

final class ClipboardGateTests: LoopbackHarness {
    private func liveRig(files: FakeFiles, clipboard: FakeClipboard) -> Rig {
        let rig = makeRig()
        rig.host.files = files
        rig.host.clipboard = clipboard
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("farhand-client-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        rig.client.incomingDirectory = dir
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.channelsAreOpen }
        return rig
    }

    private func notices(_ rig: Rig) -> [String] {
        rig.clientRec.events.compactMap { if case .notice(let t) = $0 { t } else { nil } }
    }

    private func clipboardTexts(_ rig: Rig) -> [String] {
        rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .clipboard(let c)? = $0.kind { c.text } else { nil } } }
    }

    /// With "Share clipboard with devices" off (file transfer still on), a FileRequest
    /// gets no text and no image, a client's Clipboard and clipboard image are refused,
    /// and copied files still travel.
    func testClipboardOffStopsTextAndImagesBothWaysButNotFiles() throws {
        HostService.fileRequestInterval = 0
        defer { HostService.fileRequestInterval = 1 }
        let files = FakeFiles(), clipboard = FakeClipboard()
        clipboard.allowed = false
        let rig = liveRig(files: files, clipboard: clipboard)

        files.lock.withLock { files.copied = .text("the Mac's secret") }
        rig.client.requestHostClipboard()
        waitUntil(3, "refusal notice") { self.notices(rig).contains(HostService.clipboardDisabledReason) }
        XCTAssertEqual(clipboardTexts(rig), [], "no text left the Mac")

        let png = Data([0x89, 0x50, 0x4E, 0x47] + [UInt8](repeating: 7, count: 50_000))
        files.lock.withLock { files.copied = .image(png, mimeType: "image/png") }
        rig.client.requestHostClipboard()
        waitUntil(3, "second notice") { self.notices(rig).filter { $0 == HostService.clipboardDisabledReason }.count == 2 }
        XCTAssertFalse(rig.clientRec.events.contains { if case .receivedClipboard = $0 { true } else { false } })

        // Client -> host: text is dropped (one notice a session), an image offer refused.
        let before = notices(rig).count
        rig.client.send(Channel.clipboard("from the phone"))
        rig.client.send(Channel.clipboard("again"))
        waitUntil(3, "told once") { self.notices(rig).count == before + 1 }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(notices(rig).count, before + 1, "only the first refusal is announced")
        XCTAssertFalse(rig.media.lock.withLock { rig.media.inputs.contains { if case .clipboard? = $0.kind { true } else { false } } },
                       "nothing reached the Mac's clipboard")
        rig.client.sendClipboard(png, name: "Clipboard.png", mimeType: "image/png")
        waitUntil(3, "image refused") {
            rig.clientRec.events.contains { if case .failed(_, HostService.clipboardDisabledReason, .sending, true) = $0 { true } else { false } }
        }
        XCTAssertNil(files.lock.withLock { files.clipboard })

        // Copied files are file transfer, which is on.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("s1-\(UUID().uuidString).bin")
        try Data(repeating: 3, count: 20_000).write(to: url)
        files.lock.withLock { files.copied = .files([url]) }
        rig.client.requestHostClipboard()
        waitUntil(5, "file arrived") { rig.clientRec.events.contains { if case .receivedFile = $0 { true } else { false } } }
        rig.client.end()
    }

    /// A host with no clipboard provider shares nothing (fails closed).
    func testNoClipboardProviderMeansOff() throws {
        let rig = makeRig()
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.channelsAreOpen }
        rig.client.send(Channel.clipboard("x"))
        rig.client.send(Channel.text("typed"))
        waitUntil(3, "text typed") { rig.media.lock.withLock { rig.media.inputs.contains { if case .text? = $0.kind { true } else { false } } } }
        XCTAssertFalse(rig.media.lock.withLock { rig.media.inputs.contains { if case .clipboard? = $0.kind { true } else { false } } })
        rig.client.end()
    }

    /// FileRequest: one a second, the rest are dropped.
    func testFileRequestIsRateLimited() throws {
        XCTAssertEqual(HostService.fileRequestInterval, 1)
        let files = FakeFiles()
        files.copied = .text("copied")
        let clipboard = FakeClipboard()   // held here: the host keeps its providers weakly
        let rig = liveRig(files: files, clipboard: clipboard)
        for _ in 0..<5 { rig.client.requestHostClipboard() }
        waitUntil(3, "first answer") { self.clipboardTexts(rig).count == 1 }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(clipboardTexts(rig).count, 1, "four of the five were dropped")
        Thread.sleep(forTimeInterval: 0.6)
        rig.client.requestHostClipboard()
        waitUntil(3, "answered again after a second") { self.clipboardTexts(rig).count == 2 }
        rig.client.end()
    }
}

// MARK: - S3: what a receiver takes

final class HostFileGateTests: XCTestCase {
    private func offer(_ purpose: FHFilePurpose = .save, index: UInt32 = 0, count: UInt32 = 1) -> FHFileOffer {
        var o = FHFileOffer()
        o.id = 2; o.name = "f"; o.size = 10; o.purpose = purpose; o.index = index; o.count = count
        return o
    }

    func testUnsolicitedFilesAndImagesAreRefused() {
        var gate = HostFileGate()
        XCTAssertNotNil(gate.refusal(for: offer(), clipboardShared: true), "Share Clipboard doesn't let files in")
        XCTAssertNotNil(gate.refusal(for: offer(.clipboard), clipboardShared: false))
        XCTAssertNil(gate.refusal(for: offer(.clipboard), clipboardShared: true), "like text with Share Clipboard on")
    }

    func testOneAnswerPerRequestWithinTheWindow() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var gate = HostFileGate()
        gate.requested(now: t0)
        XCTAssertNil(gate.refusal(for: offer(), clipboardShared: false, now: t0.addingTimeInterval(1)))
        XCTAssertNotNil(gate.refusal(for: offer(), clipboardShared: false, now: t0.addingTimeInterval(2)), "the request is used up")

        gate.requested(now: t0)
        XCTAssertNotNil(gate.refusal(for: offer(), clipboardShared: false, now: t0.addingTimeInterval(HostFileGate.answerWindow + 1)), "too late")

        gate.requested(now: t0)
        gate.answered()
        XCTAssertNotNil(gate.refusal(for: offer(), clipboardShared: false, now: t0.addingTimeInterval(1)), "the host said it has nothing")

        gate.requested(now: t0)
        XCTAssertNil(gate.refusal(for: offer(.clipboard), clipboardShared: false, now: t0.addingTimeInterval(1)), "a requested image")
        XCTAssertNotNil(gate.refusal(for: offer(.clipboard), clipboardShared: false, now: t0.addingTimeInterval(2)))
    }

    /// A 0.1.10 host sends the files of one answer one after another, each offer after the
    /// file before it: those are accepted, in order, and nothing beyond the announced count.
    func testFilesOfOneAnswerFollowEachOther() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var gate = HostFileGate()
        gate.requested(now: t0)
        XCTAssertNil(gate.refusal(for: offer(index: 0, count: 3), clipboardShared: false, now: t0))
        gate.activity(now: t0.addingTimeInterval(100))   // a big file took a while
        XCTAssertNil(gate.refusal(for: offer(index: 1, count: 3), clipboardShared: false, now: t0.addingTimeInterval(110)))
        XCTAssertNotNil(gate.refusal(for: offer(index: 1, count: 3), clipboardShared: false, now: t0.addingTimeInterval(111)), "not twice")
        XCTAssertNotNil(gate.refusal(for: offer(index: 2, count: 4), clipboardShared: false, now: t0.addingTimeInterval(111)), "another batch")
        XCTAssertNil(gate.refusal(for: offer(index: 2, count: 3), clipboardShared: false, now: t0.addingTimeInterval(112)))
        XCTAssertNotNil(gate.refusal(for: offer(index: 2, count: 3), clipboardShared: false, now: t0.addingTimeInterval(113)), "the answer is complete")

        gate.requested(now: t0)
        XCTAssertNil(gate.refusal(for: offer(index: 0, count: 2), clipboardShared: false, now: t0))
        XCTAssertNotNil(gate.refusal(for: offer(index: 1, count: 2), clipboardShared: false,
                                     now: t0.addingTimeInterval(HostFileGate.nextFileWindow + 1)), "the next file came far too late")
    }
}

final class IncomingBudgetTests: XCTestCase {
    private let queue = DispatchQueue(label: "budget")
    private var sent: [FHChannelMessage] = []
    private var events: [FileTransferEvent] = []
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("budget-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func transfer(free: UInt64) -> FileTransfer {
        let t = FileTransfer(space: .host, queue: queue, send: { [unowned self] in self.sent.append($0); return true },
                             bufferedAmount: { 0 }, events: { [unowned self] in self.events.append($0) })
        t.incomingDirectory = { [dir] in dir }
        t.freeSpace = { _ in free }
        return t
    }

    private func offer(_ id: UInt32, size: UInt64, purpose: FHFilePurpose = .save) -> FHChannelMessage {
        var o = FHFileOffer()
        o.id = id; o.name = "f\(id)"; o.size = size; o.purpose = purpose; o.count = 1
        var m = FHChannelMessage()
        m.fileOffer = o
        return m
    }

    private var cancels: [UInt32: String] {
        Dictionary(sent.compactMap { m -> (UInt32, String)? in
            if case .fileCancel(let c)? = m.kind { return (c.id, c.reason) }
            return nil
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Free space is counted once: offers that each fit, but not together, aren't all accepted.
    func testFreeSpaceIsSharedByConcurrentOffers() {
        let gib: UInt64 = 1 << 30
        let t = transfer(free: 10 * gib)
        queue.sync {
            t.handle(offer(1, size: 6 * gib))
            t.handle(offer(3, size: 6 * gib))   // 12 GiB promised on a 10 GiB volume
            t.handle(offer(5, size: 3 * gib))   // 9 GiB + margin still fits
        }
        XCTAssertNil(cancels[1])
        XCTAssertEqual(cancels[3], "Not enough free space.")
        XCTAssertNil(cancels[5])
        queue.sync { t.close() }
    }

    /// Clipboard data is held in memory: one at a time, capped, and nothing is reserved
    /// for a size the peer merely announced.
    func testOneClipboardItemAtATimeAndCapped() {
        let t = transfer(free: 1 << 40)
        queue.sync {
            t.handle(offer(1, size: FileLimits.maxClipboardBytes, purpose: .clipboard))
            t.handle(offer(3, size: 1000, purpose: .clipboard))
            t.handle(offer(5, size: FileLimits.maxClipboardBytes + 1, purpose: .clipboard))
        }
        XCTAssertNil(cancels[1])
        XCTAssertEqual(cancels[3], "One clipboard item at a time.")
        XCTAssertEqual(cancels[5], "That clipboard item is too big.")
        #if os(macOS)
        XCTAssertEqual(FileLimits.maxClipboardBytes, 64 << 20)
        #else
        XCTAssertEqual(FileLimits.maxClipboardBytes, 32 << 20)
        #endif
        queue.sync { t.close() }
    }
}

// MARK: - S4: Unlock is its own message

final class UnlockMessageTests: LoopbackHarness {
    func testValidation() {
        XCTAssertNil(Channel.unlockMessage(password: ""))
        XCTAssertNil(Channel.unlockMessage(password: String(repeating: "x", count: ChannelLimits.maxUnlockUTF16 + 1)), "never cut: that would be a wrong password")
        let ok = Channel.unlockMessage(password: "pä5 ")!
        XCTAssertEqual(ChannelValidator.validate(ok), ok)
        var long = FHChannelMessage()
        long.unlock.password = String(repeating: "x", count: ChannelLimits.maxUnlockUTF16 + 1)
        XCTAssertNil(ChannelValidator.validate(long))
        var empty = FHChannelMessage()
        empty.unlock = FHUnlock()
        XCTAssertNil(ChannelValidator.validate(empty))
        XCTAssertFalse(ok.isFileTransfer)
    }

    private func features(_ rig: Rig) -> FHHostFeatures? {
        rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .hostFeatures(let f)? = $0.kind { f } else { nil } }.last }
    }

    /// The host advertises it, hands the password to the provider's lock-checked typing
    /// (never to the ordinary input path), and not at all in a paused session.
    func testUnlockGoesToTheLockCheckedPathOnly() throws {
        let rig = makeRig()
        rig.client.connect()
        waitUntil(5, "channels") { rig.clientRec.channelsAreOpen }
        waitUntil(3, "features") { self.features(rig) != nil }
        XCTAssertEqual(features(rig)?.unlock, true)

        rig.client.send(Channel.unlockMessage(password: "hunter2")!)
        waitUntil(3, "unlock reached the provider") { rig.media.lock.withLock { rig.media.unlocks } == ["hunter2"] }
        XCTAssertEqual(rig.media.inputCount, 0, "not typed as ordinary text or keys")

        rig.host.paused = true
        rig.client.send(Channel.unlockMessage(password: "again")!)
        rig.client.send(Channel.ping(id: 99))
        waitUntil(3, "pong after the unlock") { rig.clientRec.pongs.contains { $0.id == 99 } }
        XCTAssertEqual(rig.media.lock.withLock { rig.media.unlocks }, ["hunter2"], "dropped while paused")
        rig.client.end()
    }

    func testTerminalOnlySessionHasNoUnlock() throws {
        let rig = makeRig()
        rig.client.options.terminalOnly = true
        rig.client.connect()
        waitUntil(5, "channels") { rig.clientRec.channelsAreOpen }
        waitUntil(3, "features") { self.features(rig) != nil }
        XCTAssertEqual(features(rig)?.unlock, false)
        rig.client.send(Channel.unlockMessage(password: "x")!)
        rig.client.send(Channel.ping(id: 7))
        waitUntil(3, "pong") { rig.clientRec.pongs.contains { $0.id == 7 } }
        XCTAssertEqual(rig.media.lock.withLock { rig.media.unlocks }, [])
        rig.client.end()
    }
}

// MARK: - S9 / S11: rejects, session ids, replay cache

final class SessionBindingTests: LoopbackHarness {
    private func signed(_ id: DeviceIdentity, to: String, session: String, _ kind: FHPeerMessageBody.OneOf_Kind) -> Data {
        try! PeerMessages.sign(PeerMessages.body(from: id.deviceID, to: to, sessionID: session, kind: kind), with: id)
    }

    /// F-18: the "not paired" reject names the offer's own session id, never an empty one.
    func testUnpairedRejectNamesTheOffersSession() throws {
        let rig = makeRig(pairedOnHost: false, pairedOnServer: true)
        var rejects: [FHPeerMessageBody] = []
        let lock = NSLock()
        var offerSession: String?
        rig.room.tamper = { frame in
            if case .relay(let r)? = frame.kind, let env = try? FHSignedPeerMessage(serializedBytes: r.payload),
               let body = try? FHPeerMessageBody(serializedBytes: env.body) {
                lock.withLock {
                    if case .offer? = body.kind { offerSession = body.sessionID }
                    if case .reject? = body.kind { rejects.append(body) }
                }
            }
            return frame
        }
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "reject") { if case .failed? = rig.clientRec.phase { true } else { false } }
        let seen = lock.withLock { rejects }
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(seen.first?.sessionID, lock.withLock { offerSession })
        XCTAssertTrue(SessionID.isValid(seen.first?.sessionID ?? ""))
        XCTAssertEqual(seen.first?.reject.reason, .notPaired)
    }

    /// F-18: a signed "not paired" with an empty session id (a host before 0.1.11, or a
    /// replay of one) no longer ends the attempt. It only changes the words if the Mac
    /// then stays silent.
    func testEmptySessionRejectIsNotAWildcard() throws {
        let saved = ClientSession.answerTimeout
        ClientSession.answerTimeout = 2
        defer { ClientSession.answerTimeout = saved }
        let hostID = DeviceIdentity.generate(), clientID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        room.pairedClients = [clientID.deviceID]
        let oldHost = ScriptedPeer(room.endpoint(deviceID: hostID.deviceID, name: "Host"))
        oldHost.onFrame = { [self] frame, transport in
            guard case .relay(let r)? = frame.kind, let env = try? FHSignedPeerMessage(serializedBytes: r.payload),
                  let body = try? FHPeerMessageBody(serializedBytes: env.body), case .offer? = body.kind else { return }
            var reject = FHSessionReject()
            reject.reason = .notPaired
            transport.relay(to: clientID.deviceID, payload: signed(hostID, to: clientID.deviceID, session: "", .reject(reject)))
        }
        let hostPeer = TrustedPeer(deviceID: hostID.deviceID, ed25519: hostID.ed25519Public, x25519: hostID.x25519Public, name: "Host", platform: 1)
        let client = ClientSession(host: hostPeer, identity: clientID, transport: room.endpoint(deviceID: clientID.deviceID),
                                   iceProvider: { IceConfig(servers: [], forceRelay: false) })
        let rec = ClientRecorder()
        client.delegate = rec
        client.delegateQueue = DispatchQueue(label: "c")
        Thread.sleep(forTimeInterval: 0.2)
        client.connect()
        waitUntil(2, "offer answered with the empty-session reject") { oldHost.relayedBodies.contains { if case .offer? = $0.kind { true } else { false } } }
        Thread.sleep(forTimeInterval: 0.7)
        if case .failed(let m)? = rec.phase { XCTFail("the wildcard reject ended the session: \(m)") }
        waitUntil(4, "times out with the hint") {
            if case .failed(let m)? = rec.phase { return m.contains("may no longer have this device paired") }
            return false
        }
    }

    /// Words for what only the server said: they name the service, not the Mac.
    func testServerAssertedStatesNameTheService() {
        XCTAssertTrue(ClientSession.serviceSaysRemoved("Studio").hasPrefix("The Farhand service reports"))
        XCTAssertTrue(ClientSession.serviceSaysNotPaired("Studio").hasPrefix("The Farhand service reports"))
        let rig = makeRig(pairedOnHost: true, pairedOnServer: false)
        rig.client.connect()
        waitUntil(3, "refused by the room") {
            if case .failed(let m)? = rig.clientRec.phase { return m == ClientSession.serviceSaysNotPaired("Host") }
            return false
        }
    }

    /// F-19: a paired device can't end, or feed candidates into, another device's session,
    /// and a message with a malformed session id is dropped.
    func testOnlyTheSessionsPeerCanEndIt() throws {
        let rig = makeRig()
        let lock = NSLock()
        var session: String?
        rig.room.tamper = { frame in
            if case .relay(let r)? = frame.kind, let env = try? FHSignedPeerMessage(serializedBytes: r.payload),
               let body = try? FHPeerMessageBody(serializedBytes: env.body), case .offer? = body.kind {
                lock.withLock { session = body.sessionID }
            }
            return frame
        }
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live }
        let sid = try XCTUnwrap(lock.withLock { session })
        let hostID = try XCTUnwrap(rig.hostIdentity)

        // A second paired device that learned the session id (the server sees it).
        let other = DeviceIdentity.generate()
        XCTAssertTrue(rig.hostTrust.add(TrustedPeer(deviceID: other.deviceID, ed25519: other.ed25519Public, x25519: other.x25519Public, name: "Other", platform: 2)))
        rig.room.pairedClients.insert(other.deviceID)
        let peer = ScriptedPeer(rig.room.endpoint(deviceID: other.deviceID))
        Thread.sleep(forTimeInterval: 0.2)
        var end = FHSessionEnd()
        end.reason = .user
        peer.transport.relay(to: hostID.deviceID, payload: signed(other, to: hostID.deviceID, session: sid, .end(end)))
        Thread.sleep(forTimeInterval: 0.6)
        if case .live = rig.host.sessionPhase {} else { XCTFail("another device ended the session") }
        XCTAssertEqual(rig.clientRec.phase, .live)

        // Malformed session ids never reach the session logic.
        for bad in ["", sid.uppercased(), String(sid.dropLast())] {
            peer.transport.relay(to: hostID.deviceID, payload: signed(other, to: hostID.deviceID, session: bad, .end(end)))
        }
        Thread.sleep(forTimeInterval: 0.4)
        if case .live = rig.host.sessionPhase {} else { XCTFail("a malformed session id was acted on") }
        rig.client.end()
    }
}

final class ReplayCacheTests: XCTestCase {
    private let sender = DeviceIdentity.generate()
    private let receiver = DeviceIdentity.generate()

    private func message(at ms: UInt64) -> Data {
        let body = PeerMessages.body(from: sender.deviceID, to: receiver.deviceID, sessionID: Data.random(16).hex, nowMs: ms,
                                     kind: .end(FHSessionEnd()))
        return try! PeerMessages.sign(body, with: sender)
    }

    private func verify(_ v: PeerMessageVerifier, _ wire: Data, at ms: UInt64) -> PeerMessageError? {
        if case .failure(let e) = v.verify(wire, nowMs: ms, trustedKey: { $0 == self.sender.deviceID ? self.sender.ed25519Public : nil }) { return e }
        return nil
    }

    func testSessionIDForm() {
        XCTAssertTrue(SessionID.isValid(Data.random(16).hex))
        for bad in ["", "abc", String(repeating: "A", count: 32), String(repeating: "g", count: 32), String(repeating: "a", count: 33)] {
            XCTAssertFalse(SessionID.isValid(bad), bad)
        }
    }

    /// F-19 (a): what was signed before this process started may have been accepted by the
    /// one before it, whose cache is gone.
    func testMessageSignedBeforeTheCacheBeganIsStale() {
        let start: UInt64 = 1_800_000_000_000
        let v = PeerMessageVerifier(receiverID: receiver.deviceID, notBeforeMs: start)
        XCTAssertEqual(verify(v, message(at: start - 1), at: start + 500), .stale, "captured before the restart")
        XCTAssertNil(verify(v, message(at: start), at: start + 500), "created as the host started")
        XCTAssertNil(verify(v, message(at: start + 400), at: start + 500), "a client connecting right after launch")
        // Without a start time (clients, vectors) only the ±120 s window applies.
        XCTAssertNil(verify(PeerMessageVerifier(receiverID: receiver.deviceID), message(at: start - 1), at: start + 500))
    }

    /// F-19 (c): the cache is bounded per sender; a full share refuses new messages
    /// instead of forgetting nonces, and entries leave when they expire.
    func testCacheIsBoundedAndNeverForgetsLiveNonces() {
        let t0: UInt64 = 1_800_000_000_000
        let v = PeerMessageVerifier(receiverID: receiver.deviceID)
        let first = message(at: t0)
        XCTAssertNil(verify(v, first, at: t0))
        for _ in 1..<PeerMessageVerifier.maxNoncesPerSender { XCTAssertNil(verify(v, message(at: t0), at: t0)) }
        XCTAssertEqual(v.cachedNonceCount, PeerMessageVerifier.maxNoncesPerSender)
        XCTAssertEqual(verify(v, message(at: t0), at: t0), .rateLimited, "full: refused, nothing evicted")
        XCTAssertEqual(verify(v, first, at: t0 + 1000), .replay, "the oldest nonce is still remembered")
        XCTAssertEqual(v.cachedNonceCount, PeerMessageVerifier.maxNoncesPerSender, "the map didn't grow")

        // Past the retention window everything expired: room again, and the old message is
        // stale by its timestamp, so forgetting its nonce is safe.
        let later = t0 + PeerMessageVerifier.retentionMs + 1
        XCTAssertNil(verify(v, message(at: later), at: later))
        XCTAssertEqual(v.cachedNonceCount, 1)
        XCTAssertEqual(verify(v, first, at: later), .stale)
    }

    func testThrottleForUnpairedSendersIsBounded() {
        var t = OfferThrottle(maxPerWindow: 2, minInterval: 5, maxPeers: 3)
        let t0 = Date(timeIntervalSince1970: 5_000)
        for id in ["a", "b", "c"] { XCTAssertTrue(t.allow(id, now: t0)) }
        XCTAssertFalse(t.allow("d", now: t0.addingTimeInterval(1)), "no room for a fourth sender")
        XCTAssertFalse(t.allow("a", now: t0.addingTimeInterval(1)), "min interval")
        XCTAssertTrue(t.allow("d", now: t0.addingTimeInterval(61)), "the others expired")
    }
}

// MARK: - S10: challenge and result belong to one ceremony

final class PairingCeremonyTests: XCTestCase {
    private func spin(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return false
    }

    private func trust() -> TrustStore {
        TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json"))
    }

    func testCeremonyRule() {
        let h = Data(repeating: 1, count: 32), other = Data(repeating: 2, count: 32)
        let n = Data(repeating: 3, count: 16), m = Data(repeating: 4, count: 16)
        typealias P = PairingCrypto
        XCTAssertEqual(P.ceremony(requestHash: h, expectedRequestHash: h, hostBinds: true), .bound)
        XCTAssertEqual(P.ceremony(requestHash: other, expectedRequestHash: h, hostBinds: true), .foreign)
        XCTAssertEqual(P.ceremony(requestHash: other, expectedRequestHash: h, hostBinds: false), .foreign, "a named ceremony must be this one")
        XCTAssertEqual(P.ceremony(requestHash: Data(), expectedRequestHash: h, hostBinds: false), .unbound)
        XCTAssertEqual(P.ceremony(requestHash: Data(), expectedRequestHash: h, hostBinds: true), .foreign, "stripped")
        XCTAssertEqual(P.ceremony(requestHash: h, hostNonce: n, expectedRequestHash: h, expectedHostNonce: n, hostBinds: true), .bound)
        XCTAssertEqual(P.ceremony(requestHash: h, hostNonce: m, expectedRequestHash: h, expectedHostNonce: n, hostBinds: true), .foreign)
        XCTAssertEqual(P.ceremony(requestHash: h, hostNonce: Data(), expectedRequestHash: h, expectedHostNonce: n, hostBinds: true), .foreign)
        XCTAssertEqual(P.ceremony(requestHash: Data(), hostNonce: n, expectedRequestHash: h, expectedHostNonce: n, hostBinds: false), .foreign)
        XCTAssertEqual(P.ceremony(requestHash: Data(), hostNonce: Data(), expectedRequestHash: h, expectedHostNonce: n, hostBinds: false), .unbound)
    }

    func testInviteCarriesTheBindingFlag() throws {
        let id = DeviceIdentity.generate()
        var invite = PairingInvite(hostDeviceID: id.deviceID, hostEd25519: id.ed25519Public, hostX25519: id.x25519Public,
                                   inviteSecret: Data.random(16), hostName: "Mac", bindsCeremony: true)
        XCTAssertTrue(invite.url.absoluteString.hasSuffix("&b=1"))
        XCTAssertEqual(try PairingInvite(url: invite.url), invite)
        invite.bindsCeremony = false
        XCTAssertFalse(invite.url.absoluteString.contains("b=1"))
        XCTAssertFalse(try PairingInvite(url: invite.url).bindsCeremony)
    }

    /// What the host signs now names the request, so the client can check it.
    func testNewHostBindsChallengeAndResult() throws {
        let hostID = DeviceIdentity.generate(), clientID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        let rec = PairingRecorder()
        let host = HostService(identity: hostID, trust: trust(), transport: room.endpoint(deviceID: hostID.deviceID), api: nil,
                               hostName: "Mac", iceProvider: { IceConfig(servers: [], forceRelay: false) })
        host.delegate = rec
        host.delegateQueue = DispatchQueue(label: "d")
        host.start()
        XCTAssertTrue(spin(2) { if case .connected = host.transportStateForTests { return true }; return false })
        host.openPairing()
        XCTAssertTrue(spin(2) { if case .showingCode = rec.host { return true }; return false })
        guard case .showingCode(let invite, _)? = rec.host else { return XCTFail() }
        XCTAssertTrue(invite.bindsCeremony)

        // A hand-made guest, to read exactly what the host sends.
        var info = FHDeviceInfo()
        info.deviceID = clientID.deviceID
        info.keys = clientID.keys
        info.name = "Guest"
        var body = FHPairRequestBody()
        body.client = info
        body.hostDeviceID = hostID.deviceID
        body.clientNonce = Data.random(16)
        let request = try PairingCrypto.makeRequest(body, identity: clientID, inviteSecret: invite.inviteSecret)
        let endpoint = room.endpoint(deviceID: clientID.deviceID)
        endpoint.windowToken = invite.windowToken
        let guest = ScriptedPeer(endpoint)
        XCTAssertTrue(spin(2) { if case .connected = endpoint.state { return true }; return false })
        var m = FHPairingMessage()
        m.request = request
        endpoint.sendPairing(to: hostID.deviceID, m)
        func pairing() -> [FHPairingMessage] { guest.frames.compactMap { if case .pairing(let p)? = $0.kind { p.message } else { nil } } }
        XCTAssertTrue(spin(2) { !pairing().isEmpty })
        let challenge = try PairingCrypto.verifyChallenge(pairing()[0].challenge, hostEd25519: hostID.ed25519Public)
        XCTAssertEqual(challenge.requestHash, Data(SHA256.hash(data: request.body)))

        host.rejectPairing()
        XCTAssertTrue(spin(2) { pairing().count == 2 })
        let result = try PairingCrypto.verifyResult(pairing()[1].result, hostEd25519: hostID.ed25519Public)
        XCTAssertFalse(result.approved)
        XCTAssertEqual(result.requestHash, challenge.requestHash)
        XCTAssertEqual(result.hostNonce, challenge.hostNonce)
    }

    /// Plays a host for a real ClientPairing: `bound` as 0.1.11 signs, or as 0.1.10 did,
    /// optionally preceded by an approval replayed from an older ceremony.
    private func pair(inviteBinds: Bool, hostBindsReplies: Bool, replayFirst: Bool = false) -> ([ClientPairingPhase], TrustStore, String) {
        let hostID = DeviceIdentity.generate(), clientID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        let secret = Data.random(16)
        let invite = PairingInvite(hostDeviceID: hostID.deviceID, hostEd25519: hostID.ed25519Public, hostX25519: hostID.x25519Public,
                                   inviteSecret: secret, hostName: "Mac", bindsCeremony: inviteBinds)
        let hostEndpoint = room.endpoint(deviceID: hostID.deviceID)
        let host = ScriptedPeer(hostEndpoint)
        _ = spin(1) { if case .connected = hostEndpoint.state { return true }; return false }
        hostEndpoint.setPairingWindow(ttlSeconds: 60, windowToken: invite.windowToken)
        host.onFrame = { frame, transport in
            guard case .pairing(let p)? = frame.kind, case .request(let req)? = p.message.kind else { return }
            let nonce = Data.random(16)
            func send(_ build: (inout FHPairingMessage) throws -> Void) {
                var m = FHPairingMessage()
                try? build(&m)
                transport.sendPairing(to: clientID.deviceID, m)
            }
            func result(hash: Data, nonce: Data) -> FHPairResultBody {
                var r = FHPairResultBody()
                r.hostDeviceID = hostID.deviceID; r.clientDeviceID = clientID.deviceID; r.approved = true
                r.requestHash = hash; r.hostNonce = nonce
                return r
            }
            if replayFirst {
                // Signed by this host in some earlier ceremony with the same client.
                var old = FHPairChallengeBody()
                old.hostDeviceID = hostID.deviceID; old.clientDeviceID = clientID.deviceID
                old.hostNonce = Data.random(16); old.requestHash = Data(repeating: 9, count: 32)
                send { $0.challenge = try PairingCrypto.signChallenge(old, identity: hostID) }
            }
            var c = FHPairChallengeBody()
            c.hostDeviceID = hostID.deviceID; c.clientDeviceID = clientID.deviceID; c.hostNonce = nonce
            if hostBindsReplies { c.requestHash = PairingCrypto.requestHash(req.body) }
            send { $0.challenge = try PairingCrypto.signChallenge(c, identity: hostID) }
            if replayFirst {
                send { $0.result = try PairingCrypto.signResult(result(hash: Data(repeating: 9, count: 32), nonce: Data.random(16)), identity: hostID) }
                return   // the host user never approves this ceremony
            }
            send {
                $0.result = try PairingCrypto.signResult(hostBindsReplies ? result(hash: PairingCrypto.requestHash(req.body), nonce: nonce)
                                                                          : result(hash: Data(), nonce: Data()), identity: hostID)
            }
        }
        let store = trust()
        let rec = PairingRecorder()
        let pairing = ClientPairing(invite: invite, identity: clientID, trust: store, transport: room.endpoint(deviceID: clientID.deviceID), deviceName: "Phone")
        pairing.delegate = rec
        pairing.delegateQueue = DispatchQueue(label: "c")
        pairing.start()
        _ = spin(1.5) { if case .paired? = rec.client { return true }; return false }
        withExtendedLifetime(host) {}
        return (rec.lock.withLock { rec.clientPhases }, store, hostID.deviceID)
    }

    func testClientAcceptsBoundRepliesAndOldHostsUnboundOnes() {
        for (invite, replies) in [(true, true), (false, false), (false, true)] {
            let (phases, store, hostID) = pair(inviteBinds: invite, hostBindsReplies: replies)
            if case .paired? = phases.last {} else { XCTFail("invite b=\(invite), bound replies=\(replies): \(phases)") }
            XCTAssertNotNil(store.peer(hostID))
        }
    }

    /// A server can't get the lenient treatment by removing the binding: the invite, which
    /// it never sees, said this host binds.
    func testStrippedBindingIsIgnoredWhenTheInviteSaysTheHostBinds() {
        let (phases, store, hostID) = pair(inviteBinds: true, hostBindsReplies: false)
        XCTAssertNil(store.peer(hostID), "nothing trusted")
        XCTAssertFalse(phases.contains { if case .showCode = $0 { true } else if case .paired = $0 { true } else { false } },
                       "the unbound challenge was ignored, so no code was shown: \(phases)")
    }

    /// An approval signed in an earlier ceremony, replayed into this one, pairs nothing.
    func testReplayedApprovalFromAnOlderCeremonyIsIgnored() {
        let (phases, store, hostID) = pair(inviteBinds: true, hostBindsReplies: true, replayFirst: true)
        XCTAssertNil(store.peer(hostID), "the replayed approval must not be trusted")
        if case .showCode? = phases.last {} else { XCTFail("expected to keep showing the code, got \(phases)") }
        XCTAssertEqual(phases.filter { if case .showCode = $0 { true } else { false } }.count, 1, "the replayed challenge showed no code")
    }
}

// MARK: - S2: pairing while a device is in control

private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

final class PairingWhileControlledTests: LoopbackHarness {
    private func pairingPhase(_ host: HostService) -> HostPairingPhase { host.queue.sync { host.pairingPhase } }

    /// No new invite while a device is connecting or in control, by any route.
    func testPairingCannotStartWhileControlled() throws {
        let rig = makeRig()
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live }
        rig.host.openPairing()
        waitUntil(2, "refused") { self.pairingPhase(rig.host) == .failed(HostService.pairingWhileControlledMessage) }
        XCTAssertFalse(rig.room.pairingWindowOpen, "no window on the server either")
        rig.client.end()
        waitUntil(3, "idle") { rig.host.sessionPhase == .idle }
        rig.host.openPairing()
        waitUntil(2, "allowed again") { if case .showingCode = self.pairingPhase(rig.host) { true } else { false } }
    }

    /// A pairing that was open when the session started: Copy Link (rotate) is refused, and
    /// approving needs the owner check; only a yes pairs.
    func testApprovalWhileControlledNeedsTheOwner() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.host.openPairing()
        waitUntil(2, "code") { if case .showingCode = self.pairingPhase(rig.host) { true } else { false } }
        guard case .showingCode(let invite, _) = pairingPhase(rig.host) else { return XCTFail() }

        let newID = DeviceIdentity.generate()
        let rec = PairingRecorder()
        let newTrust = TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json"))
        let pairing = ClientPairing(invite: invite, identity: newID, trust: newTrust, transport: rig.room.endpoint(deviceID: newID.deviceID), deviceName: "Second")
        pairing.delegate = rec
        pairing.delegateQueue = DispatchQueue(label: "p")
        pairing.start()
        waitUntil(3, "code on the new device") { if case .showCode? = rec.client { true } else { false } }
        guard case .showCode(let code)? = rec.client else { return XCTFail() }

        rig.client.connect()   // the already-paired device takes control
        waitUntil(5, "live") { rig.clientRec.phase == .live }

        let lock = NSLock()
        var asked = 0, answer = false
        rig.host.confirmOwner = { done in
            let a: Bool = lock.withLock { asked += 1; return answer }
            DispatchQueue.global().async { done(a) }
        }
        rig.host.approvePairing(code: code)
        waitUntil(2, "owner asked") { lock.withLock { asked } == 1 }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertNil(rig.hostTrust.peer(newID.deviceID), "the right code alone doesn't pair while controlled")
        if case .confirming = pairingPhase(rig.host) {} else { XCTFail("still waiting for the owner: \(pairingPhase(rig.host))") }

        lock.withLock { answer = true }
        rig.host.approvePairing(code: code)
        waitUntil(3, "paired after the owner check") { rig.hostTrust.peer(newID.deviceID) != nil }
        XCTAssertEqual(lock.withLock { asked }, 2)
        rig.client.end()
    }

    func testRotatingTheInviteIsRefusedWhileControlled() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.host.openPairing()
        waitUntil(2, "code") { if case .showingCode = self.pairingPhase(rig.host) { true } else { false } }
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live }
        let links = Tally()
        rig.host.rotateInvite { _ in links.add() }
        waitUntil(2, "refused") { self.pairingPhase(rig.host) == .failed(HostService.pairingWhileControlledMessage) }
        XCTAssertEqual(links.count, 0, "no link was handed out")
        rig.client.end()
    }
}

// MARK: - S12: knowing a password is saved without reading it

final class SavedPasswordExistenceTests: XCTestCase {
    func testExistenceQueryNeverAsksForTheData() throws {
        let store = KeychainKeyStore(service: "ai.pmnotes.farhand.test-existence", account: UUID().uuidString, legacyFallback: true)
        let q = try store.existenceQuery()
        XCTAssertNil(q[kSecReturnData as String], "the secret must not be requested")
        XCTAssertNil(q[kSecReturnRef as String])
        XCTAssertEqual(q[kSecReturnAttributes as String] as? Bool, true)
        XCTAssertFalse(store.exists())
        XCTAssertFalse(SavedMacPasswords.isSaved(hostID: Data.random(16).hex), "nothing saved for a made-up host")
    }
}

// MARK: - S13: the rollback counter can't be deleted to bring an old list back

final class TrustStoreCounterTests: XCTestCase {
    private var dir: URL!
    private let secrets = InMemoryKeyStore()
    private let counters = InMemoryStateCounters()

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("trust-ctr-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var url: URL { dir.appendingPathComponent("trusted-clients.json") }
    private var aside: URL { url.appendingPathExtension("rejected") }
    private func auth() -> StateAuthenticator { StateAuthenticator(secrets: secrets, counters: counters) }
    private func open() -> TrustStore { TrustStore.clients(in: dir, authenticator: auth()) }
    private func peer(_ name: String = "Phone") -> TrustedPeer {
        let id = DeviceIdentity.generate()
        return TrustedPeer(deviceID: id.deviceID, ed25519: id.ed25519Public, x25519: id.x25519Public, name: name, platform: 2)
    }

    /// Writes a file exactly as 0.1.10 did: generation `gen` in the payload, same MAC,
    /// and (unless told otherwise) the counter item beside the key.
    private func write010File(_ peers: [TrustedPeer], flags: [String: Bool] = [:], generation gen: UInt64, counter: Bool = true) throws {
        struct Payload: Codable { var peers: [TrustedPeer]; var flags: [String: Bool]; var generation: UInt64? }
        struct Envelope: Codable { var format: String; var payload: Data; var mac: Data }
        let a = auth()
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        let payload = try enc.encode(Payload(peers: peers, flags: flags, generation: gen))
        let env = Envelope(format: "farhand-trust-v2", payload: payload,
                           mac: StateAuthenticator.mac(payload, label: url.lastPathComponent, key: try a.key()))
        try FileKeyStore(url: url).save(try enc.encode(env))
        if counter { try a.setGeneration(gen, for: url) }
    }

    /// Fresh install: nothing on disk, nothing in the keychain.
    func testFreshInstall() throws {
        let s = open()
        XCTAssertNil(s.problem)
        XCTAssertTrue(s.all.isEmpty)
        XCTAssertNil(try auth().generation(for: url), "opening a store writes nothing")
        let p = peer()
        XCTAssertTrue(s.add(p))
        let recorded = try XCTUnwrap(try auth().generation(for: url))
        XCTAssertGreaterThan(recorded, 1_700_000_000_000, "a new counter starts at the current time, above any earlier file")
        let again = open()
        XCTAssertNil(again.problem)
        XCTAssertEqual(again.peer(p.deviceID), p)
        XCTAssertTrue(again.setFlag("host.paused", true))
        XCTAssertEqual(try auth().generation(for: url), recorded + 1)
        XCTAssertNil(open().problem)
    }

    /// An install made by 0.1.10 (key, counter and file, small generation) loads unchanged,
    /// keeps its devices and flags, and carries on counting from where it was.
    func testExistingInstallWithKeyCounterAndFileKeepsItsPairings() throws {
        let a = peer("iPhone"), b = peer("iPad")
        try write010File([a, b], flags: ["host.paused": true, "host.terminalDisabled": true], generation: 7)
        let before = try Data(contentsOf: url)

        let s = open()
        XCTAssertNil(s.problem)
        XCTAssertEqual(Set(s.all.map(\.deviceID)), [a.deviceID, b.deviceID])
        XCTAssertTrue(s.flag("host.paused"))
        XCTAssertTrue(s.flag("host.terminalDisabled"))
        XCTAssertEqual(try Data(contentsOf: url), before, "loading rewrites nothing")
        XCTAssertEqual(try auth().generation(for: url), 7)
        XCTAssertFalse(FileManager.default.fileExists(atPath: aside.path))

        XCTAssertTrue(s.remove(b.deviceID))
        XCTAssertEqual(try auth().generation(for: url), 8, "the same counter, one higher")
        let r = open()
        XCTAssertNil(r.problem)
        XCTAssertEqual(r.all.map(\.deviceID), [a.deviceID])
        XCTAssertTrue(r.flag("host.paused"))
    }

    /// 0.1.10 accepted a file one or more writes ahead of its counter (the counter update
    /// failed): still accepted, and the counter catches up.
    func testExistingInstallWhoseCounterLagsIsStillAccepted() throws {
        let a = peer()
        try write010File([a], generation: 9, counter: false)
        try auth().setGeneration(7, for: url)
        let s = open()
        XCTAssertNil(s.problem)
        XCTAssertNotNil(s.peer(a.deviceID))
        XCTAssertEqual(try auth().generation(for: url), 9)
    }

    /// The attack: delete the counter item, restore an older signed list (one that still
    /// has a revoked device and no pause). It must fail closed and say so, not be taken
    /// as a first file.
    func testCounterDeletedFailsClosedVisibly() throws {
        let revoked = peer("Revoked phone")
        try write010File([revoked], generation: 5)
        let old = try Data(contentsOf: url)
        let s = open()
        XCTAssertTrue(s.remove(revoked.deviceID))
        XCTAssertTrue(s.setFlag("host.paused", true))

        try counters.store(for: url).delete()   // what same-user malware can do
        try old.write(to: url)

        let r = open()
        XCTAssertEqual(r.problem, .rejected(.missingCounter))
        XCTAssertTrue(r.all.isEmpty, "nobody is trusted")
        XCTAssertNil(r.peer(revoked.deviceID))
        XCTAssertNotNil(r.problem?.message)
        XCTAssertEqual(try Data(contentsOf: aside), old, "the file is kept aside as evidence, not destroyed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(try auth().generation(for: url), "rejecting writes no counter")
    }

    /// After that rejection the old file can't be slipped in later either: the counter made
    /// when the owner pairs again starts above every file written before.
    func testOldFileStaysRejectedAfterTheOwnerPairsAgain() throws {
        let revoked = peer("Revoked phone")
        try write010File([revoked], generation: 5)
        let old = try Data(contentsOf: url)
        try write010File([], generation: 9)             // the list after the revoke, written later
        let newest = try Data(contentsOf: url)
        try counters.store(for: url).delete()
        try old.write(to: url)
        let r = open()
        XCTAssertEqual(r.problem, .rejected(.missingCounter))

        let fresh = peer("New phone")
        XCTAssertTrue(r.add(fresh), "the owner can pair again")
        XCTAssertNil(open().problem)

        for stale in [old, newest] {   // any generation from before, lower or higher than the one restored first
            try stale.write(to: url)
            let again = open()
            XCTAssertEqual(again.problem, .rejected(.rollback))
            XCTAssertNil(again.peer(revoked.deviceID))
            XCTAssertTrue(again.add(fresh))
        }
        XCTAssertNotNil(open().peer(fresh.deviceID))
    }

    /// Counter and file both deleted looks like a new install (nothing is trusted, which is
    /// safe); an old file restored after the next pairing is still refused.
    func testCounterAndFileDeletedThenOldFileRestored() throws {
        let revoked = peer("Revoked phone")
        try write010File([revoked], generation: 5)
        let old = try Data(contentsOf: url)
        try counters.store(for: url).delete()
        try FileManager.default.removeItem(at: url)
        let s = open()
        XCTAssertNil(s.problem)
        XCTAssertTrue(s.all.isEmpty)
        XCTAssertTrue(s.add(peer("New phone")))
        try old.write(to: url)
        XCTAssertEqual(open().problem, .rejected(.rollback))
    }

    /// A counter that can't be read (locked keychain) is not a missing counter: nothing is
    /// moved aside, and the list is back once the keychain unlocks.
    func testUnreadableCounterIsNotTreatedAsMissing() throws {
        let a = peer()
        try write010File([a], generation: 3)
        let before = try Data(contentsOf: url)
        let counter = try XCTUnwrap(counters.store(for: url) as? InMemoryKeyStore)
        counter.failure = .keychain(errSecInteractionNotAllowed)
        let s = open()
        guard case .keyUnavailable = s.problem else { return XCTFail("expected keyUnavailable, got \(String(describing: s.problem))") }
        XCTAssertEqual(try Data(contentsOf: url), before, "the file is untouched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: aside.path))
        XCTAssertFalse(s.add(peer()), "writes refused meanwhile")
        counter.failure = nil
        XCTAssertTrue(s.reloadIfKeyUnavailable())
        XCTAssertNotNil(s.peer(a.deviceID))
    }

    /// The counter is recorded before the first file: if it can't be, nothing is written,
    /// so no install ends up with a signed file and no counter.
    func testFirstWriteFailsWhenTheCounterCannotBeRecorded() throws {
        let s = open()
        let counter = try XCTUnwrap(counters.store(for: url) as? InMemoryKeyStore)
        counter.failure = .keychain(errSecInteractionNotAllowed)
        XCTAssertFalse(s.add(peer()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        counter.failure = nil
        XCTAssertTrue(s.add(peer()))
        XCTAssertNil(open().problem)
    }

    /// The client's host list follows the same rule.
    func testHostListWithDeletedCounterIsRejectedToo() throws {
        let hostsURL = dir.appendingPathComponent("trusted-hosts.json")
        let s = TrustStore.hosts(in: dir, authenticator: auth())
        XCTAssertTrue(s.add(peer("Mac")))
        try counters.store(for: hostsURL).delete()
        XCTAssertEqual(TrustStore.hosts(in: dir, authenticator: auth()).problem, .rejected(.missingCounter))
    }
}
