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

    func setPairingWindow(ttlSeconds: UInt32) {
        var f = FHSignalingFrame()
        var w = FHPairingWindow()
        w.ttlSeconds = ttlSeconds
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
    private let api: APIClient
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var pingTimer: DispatchSourceTimer?
    private var attempt = 0
    private var stopped = true
    private var generation = 0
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
            let log = self.log
            self.task?.send(.data(data)) { err in
                if let err { log.error("send failed: \(err.localizedDescription, privacy: .public)") }
            }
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
                let req = try await api.roomRequest(hostID: hostID)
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
        scheduleReconnect(gen: gen, error: error)
    }

    private func scheduleReconnect(gen: Int, error: Error) {
        guard gen == generation, !stopped else { return }
        pingTimer?.cancel()
        pingTimer = nil
        task = nil
        attempt += 1
        state = .reconnecting(attempt: attempt)
        // 0.25 s, 0.5 s, 1 s, 2 s ... capped at 10 s.
        let delay = min(10.0, 0.25 * pow(2.0, Double(min(attempt - 1, 6))))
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
            self.scheduleReconnect(gen: self.generation, error: URLError(.networkConnectionLost))
        }
    }
}
