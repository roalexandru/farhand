import Foundation

/// An in-process stand-in for the HostRoom Durable Object, with the same relay
/// rules. Used by the end-to-end tests and the local loopback demo. `tamper`
/// lets a test play a malicious signaling server.
public final class InMemoryRoom: @unchecked Sendable {
    public let hostID: String
    private let lock = NSLock()
    private var endpoints: [String: Endpoint] = [:]
    /// Called for every relayed frame before delivery; return a modified frame to simulate MITM.
    public var tamper: ((FHSignalingFrame) -> FHSignalingFrame)?
    /// Device ids the "server" considers paired with the host (others are refused as clients).
    public var pairedClients: Set<String> = []
    public var pairingWindowOpen = false
    /// Token of the open window (empty: none required), like the Worker's.
    public private(set) var windowToken = Data()

    public init(hostID: String) {
        self.hostID = hostID
    }

    public func endpoint(deviceID: String, name: String = "") -> SignalingTransport {
        Endpoint(room: self, deviceID: deviceID, name: name)
    }

    /// Drops a device's connection like a revoke does.
    public func kick(_ deviceID: String, reason: FHKickReason) {
        lock.lock()
        let ep = endpoints[deviceID]
        lock.unlock()
        guard let ep else { return }
        var f = FHSignalingFrame()
        var k = FHKick()
        k.reason = reason
        f.kick = k
        ep.deliver(f)
        ep.queue.async { ep.forceClose(rejected: reason == .revoked ? "revoked" : nil) }
    }

    fileprivate func join(_ ep: Endpoint) -> FHRole? {
        let role: FHRole
        if ep.deviceID == hostID { role = .host }
        else if pairedClients.contains(ep.deviceID) { role = .client }
        else if pairingWindowOpen, windowToken.isEmpty || ep.windowToken == windowToken { role = .pairingGuest }
        else { return nil }
        lock.lock()
        let old = endpoints[ep.deviceID]
        endpoints[ep.deviceID] = ep
        let hostOnline = endpoints[hostID] != nil
        let others = endpoints.values.filter { $0 !== ep }
        lock.unlock()
        if let old, old !== ep { old.queue.async { old.forceClose(rejected: nil) } }
        ep.role = role
        var w = FHWelcome()
        w.role = role
        w.deviceID = ep.deviceID
        w.hostDeviceID = hostID
        w.hostOnline = hostOnline
        w.serverTimeMs = Clock.nowMs
        var f = FHSignalingFrame()
        f.welcome = w
        ep.deliver(f)
        for o in others where o.role == .host || role == .host {
            var p = FHPresence()
            p.online = true
            p.peer.deviceID = ep.deviceID
            p.peer.role = role
            p.peer.name = ep.name
            var pf = FHSignalingFrame()
            pf.presence = p
            o.deliver(pf)
        }
        return role
    }

    fileprivate func leave(_ ep: Endpoint) {
        lock.lock()
        guard endpoints[ep.deviceID] === ep else { lock.unlock(); return }
        endpoints.removeValue(forKey: ep.deviceID)
        let others = Array(endpoints.values)
        lock.unlock()
        for o in others where o.role == .host || ep.role == .host {
            var p = FHPresence()
            p.online = false
            p.peer.deviceID = ep.deviceID
            p.peer.role = ep.role
            var pf = FHSignalingFrame()
            pf.presence = p
            o.deliver(pf)
        }
    }

    fileprivate func route(_ frame: FHSignalingFrame, from ep: Endpoint) {
        var frame = frame
        lock.lock()
        let all = endpoints
        lock.unlock()
        switch frame.kind {
        case .relay(var r)?:
            guard ep.role == .host || ep.role == .client, let target = all[r.toDeviceID] else { return }
            guard (ep.role == .client && target.role == .host) || (ep.role == .host && target.role == .client) else { return }
            r.fromDeviceID = ep.deviceID
            frame.relay = r
            if let tamper { frame = tamper(frame) }
            target.deliver(frame)
        case .pairing(var p)?:
            p.fromDeviceID = ep.deviceID
            if ep.role == .pairingGuest, let host = all[hostID] {
                p.toDeviceID = hostID
                frame.pairing = p
                host.deliver(frame)
            } else if ep.role == .host, let target = all[p.toDeviceID] {
                frame.pairing = p
                target.deliver(frame)
            }
        case .pairingWindow(let w)?:
            if ep.role == .host {
                pairingWindowOpen = w.ttlSeconds > 0
                windowToken = w.ttlSeconds > 0 ? w.windowToken : Data()
            }
        default:
            break
        }
    }

    final class Endpoint: SignalingTransport, @unchecked Sendable {
        weak var transportDelegate: SignalingTransportDelegate?
        let room: InMemoryRoom
        let deviceID: String
        let name: String
        let queue: DispatchQueue
        var windowToken: Data?
        var role: FHRole = .unspecified
        private(set) var state: SignalingState = .idle {
            didSet { if state != oldValue { transportDelegate?.transport(self, didChange: state) } }
        }

        init(room: InMemoryRoom, deviceID: String, name: String) {
            self.room = room
            self.deviceID = deviceID
            self.name = name
            self.queue = DispatchQueue(label: "inmemory.\(deviceID.prefix(6))")
        }

        func start() {
            queue.async {
                self.state = .connecting
                if let role = self.room.join(self) {
                    self.state = .connected(role: role)
                } else {
                    self.state = .rejected("not_paired")
                }
            }
        }

        func stop() {
            queue.async { self.forceClose(rejected: nil) }
        }

        func reconnectNow() {
            queue.async {
                self.room.leave(self)
                if let role = self.room.join(self) { self.state = .connected(role: role) }
            }
        }

        func send(_ frame: FHSignalingFrame) {
            queue.async {
                guard case .connected = self.state else { return }
                self.room.route(frame, from: self)
            }
        }

        func deliver(_ frame: FHSignalingFrame) {
            queue.async { self.transportDelegate?.transport(self, didReceive: frame) }
        }

        func forceClose(rejected: String?) {
            room.leave(self)
            state = rejected.map { .rejected($0) } ?? .closed
        }
    }
}
