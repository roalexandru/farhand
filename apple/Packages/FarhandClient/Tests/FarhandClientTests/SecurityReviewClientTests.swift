import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

/// Client side of the second security review (S3, S4, S8).
final class SecurityReviewClientTests: XCTestCase {
    /// S4: nothing is typed unless the Mac says it is locked; a Mac that types Unlock
    /// itself gets the one message, an older one the keystrokes.
    func testUnlockOnlyWhileLockedAndByTheHostsOwnMessageWhenItHasOne() {
        XCTAssertNil(RemoteSessionModel.unlockMessages(password: "pw", locked: false, hostTypesUnlock: true), "unlocked meanwhile: send nothing")
        XCTAssertNil(RemoteSessionModel.unlockMessages(password: "pw", locked: false, hostTypesUnlock: false))
        XCTAssertNil(RemoteSessionModel.unlockMessages(password: "", locked: true, hostTypesUnlock: true))

        let new = RemoteSessionModel.unlockMessages(password: "pä5", locked: true, hostTypesUnlock: true)
        XCTAssertEqual(new?.count, 1)
        if case .unlock(let u)? = new?.first?.kind { XCTAssertEqual(u.password, "pä5") } else { XCTFail("expected an Unlock message") }

        // A 0.1.10 host: one TextInput per character, then Return down and up.
        let old = RemoteSessionModel.unlockMessages(password: "pä5", locked: true, hostTypesUnlock: false) ?? []
        XCTAssertEqual(old.compactMap { if case .text(let t)? = $0.kind { t.text } else { nil } }, ["p", "ä", "5"])
        XCTAssertEqual(old.count, 5)
        XCTAssertFalse(old.contains { if case .unlock? = $0.kind { true } else { false } })

        let tooLong = String(repeating: "x", count: ChannelLimits.maxUnlockUTF16 + 1)
        XCTAssertNil(RemoteSessionModel.unlockMessages(password: tooLong, locked: true, hostTypesUnlock: true), "never a cut password")
    }

    /// S3: what the Mac sends for this clipboard (text or image) lands only when asked for
    /// or with Share Clipboard on.
    func testHostClipboardNeedsARequestOrSharing() {
        XCTAssertFalse(RemoteSessionModel.acceptsHostClipboard(requested: false, sharing: false))
        XCTAssertTrue(RemoteSessionModel.acceptsHostClipboard(requested: true, sharing: false))
        XCTAssertTrue(RemoteSessionModel.acceptsHostClipboard(requested: false, sharing: true))
    }

    /// S8: OSC 52 from terminal output follows Share Clipboard and is capped.
    func testTerminalCopyFollowsShareClipboardAndIsCapped() {
        let text = Data("copied in tmux".utf8)
        XCTAssertEqual(LocalPasteboard.terminalCopy(text, sharing: true), "copied in tmux")
        XCTAssertNil(LocalPasteboard.terminalCopy(text, sharing: false), "Share Clipboard is off")
        XCTAssertNil(LocalPasteboard.terminalCopy(Data(), sharing: true))
        XCTAssertNil(LocalPasteboard.terminalCopy(Data([0xff, 0xfe, 0x00]), sharing: true), "not text")
        XCTAssertNotNil(LocalPasteboard.terminalCopy(Data(count: ChannelLimits.maxClipboardUTF8), sharing: true))
        XCTAssertNil(LocalPasteboard.terminalCopy(Data(count: ChannelLimits.maxClipboardUTF8 + 1), sharing: true), "over the cap")
    }

    /// S4: the controller stays busy from sending until the Mac reports it unlocked, so a
    /// second tap can't type the password again; and it sends nothing once unlocked.
    @MainActor
    func testUnlockControllerIsBusyUntilTheMacUnlocksAndChecksTheLockFirst() async throws {
        let id = DeviceIdentity.generate()
        let host = TrustedPeer(deviceID: id.deviceID, ed25519: id.ed25519Public, x25519: id.x25519Public, name: "Studio", platform: 1)
        let model = RemoteSessionModel(host: host) { fatalError("no session is started in this test") }
        func setLocked(_ locked: Bool) {
            var m = FHChannelMessage()
            m.hostStatus.screenLocked = locked
            model.handleMessage(m)
        }
        let unlock = model.unlocker

        // Not locked: the button does nothing and a typed password isn't sent.
        setLocked(false)
        unlock.unlockTapped()
        XCTAssertFalse(unlock.prompting)
        XCTAssertFalse(model.unlock(password: "pw"))
        unlock.password = "pw"
        unlock.submit()
        XCTAssertFalse(unlock.busy, "nothing was sent, so nothing to wait for")

        // Locked: one submit sends and holds the controller busy.
        setLocked(true)
        XCTAssertTrue(model.unlock(password: "pw"))
        unlock.unlockTapped()
        XCTAssertTrue(unlock.prompting, "no saved password: asks")
        unlock.password = "pw"
        unlock.submit()
        XCTAssertTrue(unlock.busy)
        unlock.unlockTapped()
        XCTAssertFalse(unlock.prompting, "a second tap while waiting does nothing")
        unlock.password = "pw"
        unlock.submit()
        XCTAssertTrue(unlock.busy)

        // The Mac reports it unlocked: the wait ends within its next check.
        setLocked(false)
        for _ in 0..<30 where unlock.busy { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(unlock.busy)
    }
}
