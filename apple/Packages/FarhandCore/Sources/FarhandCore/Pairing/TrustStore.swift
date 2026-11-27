import Foundation

/// A device this device has paired with (public keys only).
public struct TrustedPeer: Codable, Equatable, Identifiable, Sendable {
    public var id: String { deviceID }
    public var deviceID: String
    public var ed25519: Data
    public var x25519: Data
    public var name: String
    public var platform: Int
    public var pairedAt: Date
    public var apiBase: String

    public init(deviceID: String, ed25519: Data, x25519: Data, name: String, platform: Int, pairedAt: Date = Date(), apiBase: String = "") {
        self.deviceID = deviceID
        self.ed25519 = ed25519
        self.x25519 = x25519
        self.name = name
        self.platform = platform
        self.pairedAt = pairedAt
        self.apiBase = apiBase
    }
}

/// The authoritative local list of paired peers. Signed peer messages are only
/// accepted from devices in this list, independent of what the server says.
public final class TrustStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var peers: [String: TrustedPeer]

    public static let didChange = Notification.Name("FarhandTrustStoreDidChange")

    /// Devices allowed to control this Mac (host role). Kept apart from `hosts`
    /// so pairing *to* a Mac never lets that Mac control this one.
    public static func clients(in dir: URL = FarhandPaths.supportDirectory) -> TrustStore {
        TrustStore(url: dir.appendingPathComponent("trusted-clients.json"))
    }

    /// Macs this device can control (client role).
    public static func hosts(in dir: URL = FarhandPaths.supportDirectory) -> TrustStore {
        TrustStore(url: dir.appendingPathComponent("trusted-hosts.json"))
    }

    public init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([TrustedPeer].self, from: data) {
            peers = Dictionary(uniqueKeysWithValues: list.map { ($0.deviceID, $0) })
        } else {
            peers = [:]
        }
    }

    public var all: [TrustedPeer] {
        lock.lock(); defer { lock.unlock() }
        return peers.values.sorted { $0.pairedAt > $1.pairedAt }
    }

    public func peer(_ id: String) -> TrustedPeer? {
        lock.lock(); defer { lock.unlock() }
        return peers[id]
    }

    public func key(for id: String) -> Data? { peer(id)?.ed25519 }

    public func add(_ p: TrustedPeer) {
        // A device id is bound to its key; never accept a different key for an existing id.
        guard DeviceID.from(ed25519Public: p.ed25519) == p.deviceID else { return }
        lock.lock()
        peers[p.deviceID] = p
        lock.unlock()
        persist()
    }

    public func remove(_ id: String) {
        lock.lock()
        peers.removeValue(forKey: id)
        lock.unlock()
        persist()
    }

    private func persist() {
        let list = all
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: url, options: .atomic)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
