import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

/// The privacy screen on the client: chosen per Mac, remembered, forgotten with the Mac.
final class PrivacyChoiceTests: XCTestCase {
    func testStoredPerHostAndForgotten() {
        let suite = "farhand-privacy-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        XCTAssertEqual(PrivacyChoice.load(hostID: "a", defaults: d), .off, "off by default")
        PrivacyChoice.save(.frosted, hostID: "a", defaults: d)
        PrivacyChoice.save(.opaque, hostID: "b", defaults: d)
        XCTAssertEqual(PrivacyChoice.load(hostID: "a", defaults: d), .frosted)
        XCTAssertEqual(PrivacyChoice.load(hostID: "b", defaults: d), .opaque)
        PrivacyChoice.save(.off, hostID: "a", defaults: d)
        XCTAssertNil(d.object(forKey: "client.privacyScreen.a"), "off leaves nothing behind")
        PrivacyChoice.forget(hostID: "b", defaults: d)
        XCTAssertEqual(PrivacyChoice.load(hostID: "b", defaults: d), .off)
        d.set("garbage", forKey: "client.privacyScreen.c")
        XCTAssertEqual(PrivacyChoice.load(hostID: "c", defaults: d), .off)
        XCTAssertEqual(PrivacyChoice.menuModes, [.off, .frosted, .opaque])
    }

    /// The model offers it only when the Mac says so, shows what the Mac reports, and keeps
    /// the choice for the next session.
    @MainActor
    func testModelFollowsTheHost() {
        let id = DeviceIdentity.generate()
        let host = TrustedPeer(deviceID: id.deviceID, ed25519: id.ed25519Public, x25519: id.x25519Public, name: "Studio", platform: 1)
        defer { PrivacyChoice.forget(hostID: host.deviceID) }
        let model = RemoteSessionModel(host: host) { fatalError("no session is started in this test") }
        XCTAssertFalse(model.canHideScreen)
        XCTAssertEqual(model.privacyChoice, .off)

        var features = FHChannelMessage()
        features.hostFeatures.privacyScreen = true
        model.handleMessage(features)
        XCTAssertTrue(model.canHideScreen)

        model.setPrivacyScreen(.opaque)
        XCTAssertEqual(model.privacyScreen, .off, "shown only once the Mac reports it")
        var status = FHChannelMessage()
        status.hostStatus.privacyScreen = .opaque
        model.handleMessage(status)
        XCTAssertEqual(model.privacyScreen, .opaque)

        let next = RemoteSessionModel(host: host) { fatalError("no session is started in this test") }
        XCTAssertEqual(next.privacyChoice, .opaque, "remembered for this Mac")
    }
}
