import FarhandCore
import Foundation

/// One session a paired device had with this Mac, as Settings ▸ Devices lists it.
/// Only who, when, what kind and over which path: never anything typed, copied or sent
/// (security review F-10).
public struct HostSessionRecord: Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case screen, terminal
    }

    public var id: String
    public var deviceID: String
    public var deviceName: String
    public var kind: Kind
    public var start: Date
    /// nil while the session runs, and for one Farhand didn't see end (it quit or crashed).
    public var end: Date?
    /// `SessionStats.Route` raw value of the path the session used last; nil if unknown.
    public var route: String?
    /// The device in control covered this Mac's screen (the privacy screen) at some point.
    public var privacyScreen: Bool

    public init(id: String, deviceID: String, deviceName: String, kind: Kind, start: Date, end: Date? = nil, route: String? = nil,
                privacyScreen: Bool = false) {
        self.id = id
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.kind = kind
        self.start = start
        self.end = end
        self.route = route
        self.privacyScreen = privacyScreen
    }

    /// "Screen" or "Terminal".
    public var kindLabel: String { kind == .terminal ? "Terminal" : "Screen" }

    /// How long it lasted ("under a minute", "12 min", "1 h 5 min"); nil without an end.
    public var durationLabel: String? {
        guard let end else { return nil }
        return Self.duration(end.timeIntervalSince(start))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// The line under the device name: "Screen · 12 min · Screen hidden · Local network".
    /// `live` marks the session running right now.
    public func detail(live: Bool = false) -> String {
        var parts = [kindLabel]
        if live { parts.append("now") } else if let d = durationLabel { parts.append(d) }
        if privacyScreen { parts.append("Screen hidden") }
        if let route, let r = SessionStats.Route(rawValue: route), !r.label.isEmpty { parts.append(r.label) }
        return parts.joined(separator: " · ")
    }
}

/// The Mac's local session history: an append-only JSON-lines file next to the trust
/// store (`session-history.jsonl`, 0600), one line when a session starts and one when it
/// ends, so a session is on record from its first moment even if Farhand is killed. Only
/// the newest `limit` sessions are kept; the file is rewritten when it grows past that.
///
/// It stays on this Mac and is never sent anywhere. It is a record for the owner, not a
/// tamper-proof audit log: anything running as the user (a terminal session included)
/// can delete the file.
public final class HostSessionHistory: @unchecked Sendable {
    public static let defaultLimit = 200
    public static let didChange = Notification.Name("FarhandSessionHistoryDidChange")
    /// Lines longer than this are skipped when reading (a damaged or planted file).
    static let maxLineBytes = 4096
    /// The file is never read past this size (twice the normal maximum, with room).
    static let maxFileBytes = 512 * 1024

    public static var defaultURL: URL { FarhandPaths.supportDirectory.appendingPathComponent("session-history.jsonl") }

    private let url: URL
    private let limit: Int
    private let lock = NSLock()
    /// Oldest first.
    private var records: [HostSessionRecord] = []
    /// Lines in the file, counting those of sessions already dropped from `records`.
    private var lineCount = 0

    public init(url: URL = HostSessionHistory.defaultURL, limit: Int = HostSessionHistory.defaultLimit) {
        self.url = url
        self.limit = max(1, limit)
        let loaded = Self.read(url)
        lineCount = loaded.lines
        records = Array(loaded.records.suffix(self.limit))
    }

    /// Newest first.
    public var sessions: [HostSessionRecord] {
        lock.withLock { records.reversed() }
    }

    /// When `deviceID` last started a session, if it's still on record.
    public func lastConnected(deviceID: String) -> Date? {
        lock.withLock { records.last { $0.deviceID == deviceID }?.start }
    }

    /// Records the start of a session and returns its id for `end`.
    @discardableResult
    public func begin(deviceID: String, deviceName: String, kind: HostSessionRecord.Kind, at date: Date = Date()) -> String {
        let record = HostSessionRecord(id: UUID().uuidString, deviceID: deviceID,
                                       deviceName: String(PeerName.sanitize(deviceName).prefix(PeerName.maxLength)),
                                       kind: kind, start: Self.rounded(date))
        lock.withLock {
            records.append(record)
            append(Line(t: .start, id: record.id, at: Self.ms(record.start), deviceID: record.deviceID,
                        deviceName: record.deviceName, kind: record.kind))
            pruneLocked()
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return record.id
    }

    /// Records the end of the session `id` (once; unknown ids are ignored).
    public func end(_ id: String, route: SessionStats.Route = .unknown, at date: Date = Date()) {
        let changed: Bool = lock.withLock {
            guard let i = records.firstIndex(where: { $0.id == id }), records[i].end == nil else { return false }
            records[i].end = max(Self.rounded(date), records[i].start)
            records[i].route = route == .unknown ? nil : route.rawValue
            append(Line(t: .end, id: id, at: Self.ms(records[i].end!), route: records[i].route))
            return true
        }
        if changed { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    /// Notes that the session `id` covered this Mac's screen (once; unknown ids are ignored).
    public func notePrivacyScreen(_ id: String, at date: Date = Date()) {
        let changed: Bool = lock.withLock {
            guard let i = records.firstIndex(where: { $0.id == id }), !records[i].privacyScreen else { return false }
            records[i].privacyScreen = true
            append(Line(t: .privacy, id: id, at: Self.ms(max(Self.rounded(date), records[i].start))))
            return true
        }
        if changed { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    // MARK: file

    struct Line: Codable {
        /// `privacy`: the session covered the screen. Builds before it skip the line.
        enum T: String, Codable { case start, end, privacy }
        var t: T
        var id: String
        /// Milliseconds since 1970.
        var at: Int64
        var deviceID: String?
        var deviceName: String?
        var kind: HostSessionRecord.Kind?
        var route: String?

        enum CodingKeys: String, CodingKey {
            case t, id, at, deviceID = "device_id", deviceName = "device_name", kind, route
        }
    }

    private static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
    private static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1000) }
    /// What the file can hold (milliseconds), so a record reads back equal.
    private static func rounded(_ d: Date) -> Date { date(ms(d)) }

    private static func encode(_ line: Line) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard var data = try? encoder.encode(line) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Reads the file leniently: lines that don't parse are skipped, an end without its
    /// start is ignored, and a second start for the same id is ignored.
    static func read(_ url: URL) -> (records: [HostSessionRecord], lines: Int) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size <= maxFileBytes,
              let data = try? Data(contentsOf: url) else { return ([], 0) }
        var records: [HostSessionRecord] = []
        var index: [String: Int] = [:]
        var lines = 0
        let decoder = JSONDecoder()
        for raw in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            lines += 1
            guard raw.count <= maxLineBytes, let line = try? decoder.decode(Line.self, from: Data(raw)), !line.id.isEmpty else { continue }
            switch line.t {
            case .start:
                guard index[line.id] == nil, let deviceID = line.deviceID, let kind = line.kind else { continue }
                index[line.id] = records.count
                records.append(HostSessionRecord(id: line.id, deviceID: deviceID,
                                                 deviceName: String(PeerName.sanitize(line.deviceName ?? "").prefix(PeerName.maxLength)),
                                                 kind: kind, start: date(line.at)))
            case .privacy:
                guard let i = index[line.id] else { continue }
                records[i].privacyScreen = true
            case .end:
                guard let i = index[line.id], records[i].end == nil else { continue }
                records[i].end = max(date(line.at), records[i].start)
                records[i].route = line.route.flatMap { SessionStats.Route(rawValue: $0) }.flatMap { $0 == .unknown ? nil : $0.rawValue }
            }
        }
        return (records, lines)
    }

    /// Appends one line, creating the file 0600. Failures are ignored: the record still
    /// shows until Farhand quits, and a session never fails because its log line did.
    private func append(_ line: Line) {
        guard let data = Self.encode(line) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try? handle.write(contentsOf: data)
        try? handle.close()
        lineCount += 1
    }

    /// Keeps the newest `limit` sessions in memory, and rewrites the file once it holds
    /// the lines of more than twice that many.
    private func pruneLocked() {
        if records.count > limit { records.removeFirst(records.count - limit) }
        guard lineCount > limit * 4 else { return }
        var data = Data()
        var lines = 0
        for r in records {
            if let d = Self.encode(Line(t: .start, id: r.id, at: Self.ms(r.start), deviceID: r.deviceID, deviceName: r.deviceName, kind: r.kind)) {
                data.append(d); lines += 1
            }
            if r.privacyScreen, let d = Self.encode(Line(t: .privacy, id: r.id, at: Self.ms(r.start))) {
                data.append(d); lines += 1
            }
            if let end = r.end, let d = Self.encode(Line(t: .end, id: r.id, at: Self.ms(end), route: r.route)) {
                data.append(d); lines += 1
            }
        }
        // 0600, written to a temp file and renamed into place.
        if (try? FileKeyStore(url: url).save(data)) != nil { lineCount = lines }
    }
}
