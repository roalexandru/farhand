import FarhandCore
@testable import FarhandHost
import XCTest

/// The host's local session history (security review F-10).
final class SessionHistoryTests: XCTestCase {
    private var dir: URL!
    private var url: URL { dir.appendingPathComponent("session-history.jsonl") }

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("farhand-history-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func lines() -> [String] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func testStartAndEndAreRecordedAndReadBack() throws {
        let h = HostSessionHistory(url: url)
        XCTAssertTrue(h.sessions.isEmpty)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let id = h.begin(deviceID: "aabb", deviceName: "Alex's iPhone", kind: .screen, at: t0)
        XCTAssertEqual(h.sessions.first?.end, nil, "on record from the start")
        XCTAssertEqual(HostSessionHistory(url: url).sessions.count, 1, "the start alone is already on disk")
        h.end(id, route: .relay, at: t0.addingTimeInterval(725))
        h.end(id, route: .lan, at: t0.addingTimeInterval(9999))   // a second end changes nothing
        h.end("unknown", route: .lan)

        let expected = HostSessionRecord(id: id, deviceID: "aabb", deviceName: "Alex's iPhone", kind: .screen, start: t0,
                                         end: t0.addingTimeInterval(725), route: "relay")
        XCTAssertEqual(h.sessions, [expected])
        XCTAssertEqual(HostSessionHistory(url: url).sessions, [expected])
        XCTAssertEqual(lines().count, 2)
        XCTAssertEqual(h.lastConnected(deviceID: "aabb"), t0)
        XCTAssertNil(h.lastConnected(deviceID: "ccdd"))
        let perms = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(perms.intValue & 0o077, 0, "readable by the owner only")
    }

    /// A session that covered the screen says so, once, across a relaunch and a rewrite.
    func testPrivacyScreenIsNotedOnce() throws {
        let h = HostSessionHistory(url: url, limit: 2)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let id = h.begin(deviceID: "aabb", deviceName: "Alex's iPhone", kind: .screen, at: t0)
        h.notePrivacyScreen(id, at: t0.addingTimeInterval(5))
        h.notePrivacyScreen(id, at: t0.addingTimeInterval(9))
        h.notePrivacyScreen("unknown")
        h.end(id, route: .lan, at: t0.addingTimeInterval(300))
        XCTAssertEqual(lines().filter { $0.contains("\"privacy\"") }.count, 1)
        let back = try XCTUnwrap(HostSessionHistory(url: url).sessions.first)
        XCTAssertTrue(back.privacyScreen)
        XCTAssertEqual(back.detail(), "Screen · 5 min · Screen hidden · Local network")
        // A rewrite (many sessions later) keeps the mark for the sessions it keeps.
        for _ in 0..<12 { h.end(h.begin(deviceID: "cc", deviceName: "Mac", kind: .terminal, at: t0), at: t0) }
        let last = h.begin(deviceID: "dd", deviceName: "iPad", kind: .screen, at: t0)
        h.notePrivacyScreen(last)
        XCTAssertTrue(try XCTUnwrap(HostSessionHistory(url: url).sessions.first).privacyScreen)
    }

    func testNewestFirstAndBoundedInMemoryAndOnDisk() {
        let h = HostSessionHistory(url: url, limit: 5)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<40 {
            let id = h.begin(deviceID: "dev\(i % 3)", deviceName: "Device \(i)", kind: i % 2 == 0 ? .screen : .terminal,
                             at: t0.addingTimeInterval(Double(i) * 100))
            h.end(id, route: .lan, at: t0.addingTimeInterval(Double(i) * 100 + 30))
        }
        XCTAssertEqual(h.sessions.map(\.deviceName), ["Device 39", "Device 38", "Device 37", "Device 36", "Device 35"])
        XCTAssertLessThanOrEqual(lines().count, 5 * 4 + 2, "the file is rewritten, not grown forever")
        let again = HostSessionHistory(url: url, limit: 5)
        XCTAssertEqual(again.sessions, h.sessions)
        XCTAssertEqual(again.lastConnected(deviceID: "dev0"), t0.addingTimeInterval(3900))
    }

    func testOnlyTheAllowedFieldsReachTheFile() throws {
        let h = HostSessionHistory(url: url)
        let id = h.begin(deviceID: "aabb", deviceName: "Phone", kind: .terminal)
        h.end(id, route: .internet)
        var keys = Set<String>()
        for line in lines() {
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            keys.formUnion(obj.keys)
        }
        XCTAssertEqual(keys, ["t", "id", "at", "device_id", "device_name", "kind", "route"])
    }

    func testDamagedFileIsReadLeniently() throws {
        let good = #"{"at":1800000000000,"device_id":"aabb","device_name":"Phone‮","id":"s1","kind":"screen","t":"start"}"#
        let text = [
            "not json",
            good,
            good,                                                               // a repeated start is ignored
            #"{"at":1800000060000,"id":"nobody","t":"end"}"#,                   // an end without its start
            #"{"at":1799999990000,"id":"s1","route":"teleport","t":"end"}"#,    // ends before it starts, unknown route
            #"{"at":1800000100000,"device_id":"ccdd","id":"s2","kind":"fax","t":"start"}"#,
            #"{"at":1800000200000,"device_id":"ccdd","device_name":""# + String(repeating: "x", count: 5000) + #"","id":"s3","kind":"screen","t":"start"}"#,
        ].joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        let h = HostSessionHistory(url: url)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(h.sessions, [HostSessionRecord(id: "s1", deviceID: "aabb", deviceName: "Phone", kind: .screen, start: start, end: start)])
        // Still usable afterwards.
        h.begin(deviceID: "eeff", deviceName: "Mac", kind: .screen)
        XCTAssertEqual(HostSessionHistory(url: url).sessions.count, 2)
    }

    func testAnOversizedFileIsNotRead() throws {
        try Data(repeating: 0x41, count: HostSessionHistory.maxFileBytes + 1).write(to: url)
        XCTAssertTrue(HostSessionHistory(url: url).sessions.isEmpty)
    }

    func testLabels() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var r = HostSessionRecord(id: "a", deviceID: "d", deviceName: "Phone", kind: .screen, start: start)
        XCTAssertEqual(r.detail(), "Screen")
        XCTAssertEqual(r.detail(live: true), "Screen · now")
        r.end = start.addingTimeInterval(20)
        r.route = SessionStats.Route.lan.rawValue
        XCTAssertEqual(r.detail(), "Screen · under a minute · Local network")
        r.kind = .terminal
        r.end = start.addingTimeInterval(65 * 60)
        r.route = SessionStats.Route.relay.rawValue
        XCTAssertEqual(r.detail(), "Terminal · 1 h 5 min · Relayed")
        XCTAssertEqual(HostSessionRecord.duration(12 * 60 + 59), "12 min")
        XCTAssertEqual(HostSessionRecord.duration(2 * 3600), "2 h")
        XCTAssertEqual(HostSessionRecord.duration(-5), "under a minute")
    }

    func testTheNotificationSettingIsATrustStoreFlagDefaultOn() {
        let trust = TrustStore(url: dir.appendingPathComponent("trusted-clients.json"))
        let defaults = UserDefaults(suiteName: "farhand-history-\(UUID().uuidString)")!
        XCTAssertTrue(HostSetting.sessionNotifications.isOn(trust, defaults: defaults))
        // Off is the weaker state here, so unlike the gates no default can switch it off,
        // not before the migration, not in a Debug build, and not through the migration.
        defaults.set(false, forKey: HostSetting.sessionNotifications.legacyDefaultsKey)
        XCTAssertTrue(HostSetting.sessionNotifications.isOn(trust, defaults: defaults), "a default can't silence it")
        XCTAssertTrue(HostSetting.migrate(from: defaults, into: trust))
        XCTAssertTrue(HostSetting.sessionNotifications.isOn(trust, defaults: defaults), "nor can the migration")
        XCTAssertTrue(HostSetting.sessionNotifications.set(false, in: trust, defaults: defaults))
        XCTAssertFalse(HostSetting.sessionNotifications.isOn(trust, defaults: defaults))
        defaults.set(true, forKey: HostSetting.sessionNotifications.legacyDefaultsKey)
        XCTAssertFalse(HostSetting.sessionNotifications.isOn(trust, defaults: defaults), "a default can't turn it back on")
        XCTAssertTrue(trust.flag("host.sessionNotificationsDisabled"))
    }
}
