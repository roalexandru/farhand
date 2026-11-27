import Foundation
import os

public enum SignalingState: Equatable, Sendable {
    case idle
    case connecting
    case connected(role: FHRole)
    case reconnecting(attempt: Int)
    case rejected(String)   // 403: not paired / revoked
    case closed
}

public protocol SignalingTransportDelegate: AnyObject {
    func transport(_ transport: SignalingTransport, didChange state: SignalingState)
    func transport(_ transport: SignalingTransport, didReceive frame: FHSignalingFrame)
}

/// A connection to one host room. `SignalingClient` is the real WebSocket one;
/// tests use `InMemoryRoom`. Callbacks arrive on the transport's own queue.
public protocol SignalingTransport: AnyObject {
    var transportDelegate: SignalingTransportDelegate? { get set }
    var state: SignalingState { get }
    /// Pairing-window token presented when joining as a pairing guest (see
    /// `PairingInvite.windowToken`); nil for hosts and paired clients. Set before `start()`.
    var windowToken: Data? { get set }
    func start()
    func stop()
    func reconnectNow()
    func send(_ frame: FHSignalingFrame)
}

public extension SignalingTransport {
    func relay(to deviceID: String, payload: Data) {
        var f = FHSignalingFrame()
        var r = FHRelay()
        r.toDeviceID = deviceID
        r.payload = payload
        f.relay = r
        send(f)
    }

    func sendPairing(to deviceID: String, _ message: FHPairingMessage) {
        var f = FHSignalingFrame()
        var p = FHPairingRelay()
        p.toDeviceID = deviceID
        p.message = message
        f.pairing = p
        send(f)
    }

    /// Opens (ttl > 0) or closes the pairing window. `windowToken` is the open invite's
    /// `PairingInvite.windowToken`: the server then admits only guests that present it.
    func setPairingWindow(ttlSeconds: UInt32, windowToken: Data = Data()) {
        var f = FHSignalingFrame()
        var w = FHPairingWindow()
        w.ttlSeconds = ttlSeconds
        w.windowToken = ttlSeconds > 0 ? windowToken : Data()
        f.pairingWindow = w
        send(f)
    }
}

/// WebSocket connection to one host room. Keeps itself alive with a text ping
/// every 20 s and reconnects with backoff. All callbacks arrive on `queue`.
public final class SignalingClient: NSObject, @unchecked Sendable, URLSessionWebSocketDelegate, SignalingTransport {
    public let hostID: String
    public weak var transportDelegate: SignalingTransportDelegate?
    public let queue: DispatchQueue
    public var windowToken: Data?
    private let api: APIClient
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var pingTimer: DispatchSourceTimer?
    private var attempt = 0
    private var stopped = true
    private var generation = 0
    /// Frames sent while the socket is down (a network switch). Without this, the
    /// ICE-restart offer sent on a path change is lost and recovery waits for a retry.
    private var outbox = OutboundBuffer()
    public private(set) var state: SignalingState = .idle {
        didSet { if state != oldValue { transportDelegate?.transport(self, didChange: state) } }
    }

    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "signaling")

    public init(hostID: String, api: APIClient, queue: DispatchQueue = DispatchQueue(label: "farhand.signaling")) {
        self.hostID = hostID
        self.api = api
        self.queue = queue
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 15
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    public func start() {
        queue.async {
            guard self.stopped else { return }
            self.stopped = false
            self.attempt = 0
            self.connect()
        }
    }

    public func stop() {
        queue.async {
            self.stopped = true
            self.generation += 1
            _ = self.outbox.drain()
            self.pingTimer?.cancel()
            self.pingTimer = nil
            self.task?.cancel(with: .normalClosure, reason: nil)
            self.task = nil
            self.state = .closed
        }
    }

    /// Reconnect now (e.g. after a network change) instead of waiting for backoff.
    public func reconnectNow() {
        queue.async {
            guard !self.stopped else { return }
            self.generation += 1
            self.task?.cancel(with: .goingAway, reason: nil)
            self.task = nil
            self.attempt = 0
            self.connect()
        }
    }

    public func send(_ frame: FHSignalingFrame) {
        guard let data: Data = try? frame.serializedBytes() else { return }
        queue.async {
            guard case .connected = self.state, let t = self.task else {
                self.outbox.append(data)   // flushed on the next welcome
                return
            }
            self.write(data, on: t)
        }
    }

    private func write(_ data: Data, on t: URLSessionWebSocketTask) {
        let log = self.log
        t.send(.data(data)) { err in
            if let err { log.error("send failed: \(err.localizedDescription, privacy: .public)") }
        }
    }

    // MARK: - internals (on queue)

    private func connect() {
        guard !stopped else { return }
        state = attempt == 0 ? .connecting : .reconnecting(attempt: attempt)
        generation += 1
        let gen = generation
        Task {
            do {
                let req = try await api.roomRequest(hostID: hostID, windowToken: windowToken)
                queue.async { self.open(req, gen: gen) }
            } catch {
                queue.async { self.scheduleReconnect(gen: gen, error: error) }
            }
        }
    }

    private func open(_ req: URLRequest, gen: Int) {
        guard gen == generation, !stopped else { return }
        let t = session.webSocketTask(with: req)
        t.maximumMessageSize = 256 * 1024
        task = t
        t.resume()
        receive(t, gen: gen)
    }

    private func receive(_ t: URLSessionWebSocketTask, gen: Int) {
        t.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard gen == self.generation else { return }
                switch result {
                case .success(.data(let data)):
                    if let frame = try? FHSignalingFrame(serializedBytes: data) { self.handle(frame) }
                    self.receive(t, gen: gen)
                case .success(.string):
                    self.receive(t, gen: gen) // "pong"
                case .success:
                    self.receive(t, gen: gen)
                case .failure(let err):
                    self.handleFailure(t, gen: gen, error: err)
                }
            }
        }
    }

    private func handle(_ frame: FHSignalingFrame) {
        if case .welcome(let w)? = frame.kind {
            attempt = 0
            state = .connected(role: w.role)
            startPing()
            if let t = task { for data in outbox.drain() { write(data, on: t) } }
        }
        if case .kick(let k)? = frame.kind {
            // Any kick is final for this client: revoked, replaced by a newer
            // connection of the same device (reconnecting would ping-pong), or
            // the pairing window closed.
            stopped = true
            pingTimer?.cancel()
            pingTimer = nil
            state = k.reason == .revoked ? .rejected("revoked") : .closed
        }
        transportDelegate?.transport(self, didReceive: frame)
    }

    private func handleFailure(_ t: URLSessionWebSocketTask, gen: Int, error: Error) {
        let status = (t.response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 {
            stopped = true
            state = .rejected("not_paired")
            return
        }
        if status == 401 { Task { await api.invalidateToken() } }
        // 429 room_full (and the 4008 flood close, see urlSession(_:webSocketTask:didCloseWith:))
        // are transient but mean "slow down": don't use the sub-second first retries.
        scheduleReconnect(gen: gen, error: error, minDelay: status == 429 ? Self.throttledDelay : 0)
    }

    /// Close code the Worker uses for a socket that kept flooding (protocol README §3).
    static let floodCloseCode = 4008

    /// Minimum wait before reconnecting after the server throttled us (429 / close 4008).
    static let throttledDelay: TimeInterval = 5

    /// 0.25 s, 0.5 s, 1 s, 2 s ... capped at 10 s, never below `minDelay`.
    static func reconnectDelay(attempt: Int, minDelay: TimeInterval = 0) -> TimeInterval {
        max(minDelay, min(10.0, 0.25 * pow(2.0, Double(min(attempt - 1, 6)))))
    }

    private func scheduleReconnect(gen: Int, error: Error, minDelay: TimeInterval = 0) {
        guard gen == generation, !stopped else { return }
        pingTimer?.cancel()
        pingTimer = nil
        task = nil
        attempt += 1
        state = .reconnecting(attempt: attempt)
        let delay = Self.reconnectDelay(attempt: attempt, minDelay: minDelay)
        log.info("reconnect in \(delay, privacy: .public)s: \(error.localizedDescription, privacy: .public)")
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, gen == self.generation, !self.stopped else { return }
            self.connect()
        }
    }

    private func startPing() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 20, repeating: 20)
        timer.setEventHandler { [weak self] in self?.task?.send(.string("ping")) { _ in } }
        timer.resume()
        pingTimer = timer
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        queue.async {
            guard webSocketTask === self.task else { return }
            let throttled = closeCode.rawValue == Self.floodCloseCode
            self.scheduleReconnect(gen: self.generation, error: URLError(.networkConnectionLost),
                                   minDelay: throttled ? Self.throttledDelay : 0)
        }
    }
}

/// Short-lived, bounded queue of outgoing frames for while the socket reconnects.
/// Frames older than `maxAge` are dropped on drain: peer messages carry a signed
/// timestamp and a stale offer or candidate is worse than none.
struct OutboundBuffer {
    var maxCount = 64
    var maxAge: TimeInterval = 10
    private var items: [(data: Data, at: Date)] = []

    mutating func append(_ data: Data, now: Date = Date()) {
        items.append((data, now))
        if items.count > maxCount { items.removeFirst(items.count - maxCount) }
    }

    mutating func drain(now: Date = Date()) -> [Data] {
        defer { items.removeAll() }
        return items.filter { now.timeIntervalSince($0.at) <= maxAge }.map(\.data)
    }

    var count: Int { items.count }
}
