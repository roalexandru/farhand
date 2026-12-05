import FarhandCore
import Foundation
@preconcurrency import WebRTC

/// What a terminal session runs over: normally a terminal-only `ClientSession`; a
/// local demo in previews and screenshots; a fake in tests. Events arrive on main.
public enum TerminalLinkEvent {
    case phase(ClientPhase)
    case channelsOpen
    case message(FHChannelMessage)
    case stats(SessionStats)
}

@MainActor
public protocol TerminalLink: AnyObject {
    var onEvent: ((TerminalLinkEvent) -> Void)? { get set }
    func connect()
    func send(_ message: FHChannelMessage)
    func end()
    func reconnect()
}

/// UI-facing model for the Terminal screen (README §6, Terminal): opens a
/// terminal-only session, sends `TerminalOpen` with the view's size once the data
/// channels are up, and pipes bytes both ways. The terminal emulator itself lives
/// in the app (SwiftTerm); it plugs in through `onOutput` and `send(_:)`.
@MainActor
public final class TerminalSessionModel: ObservableObject {
    public enum State: Equatable {
        case connecting(String)
        case live
        case reconnecting
        /// The shell or the session ended; the message says why. Offer Reconnect.
        case exited(String)
        case failed(String)

        public var isOver: Bool {
            switch self {
            case .exited, .failed: true
            default: false
            }
        }
    }

    @Published public private(set) var state: State = .connecting("Starting…")
    @Published public private(set) var relayed = false
    @Published public private(set) var route: SessionStats.Route = .unknown
    /// Title set by the shell (OSC 0/2), e.g. "user@mac: ~/src". Empty until one arrives.
    @Published public var title = ""
    /// The shell has printed something (its prompt): the terminal is usable.
    @Published public private(set) var hasOutput = false

    public let hostName: String
    /// The host's device ID, for the local metrics log ("" for a demo terminal).
    public let hostID: String
    /// Receives terminal output, in order, on main. Output that arrives before a view
    /// attaches is kept and delivered when this is set.
    public var onOutput: ((Data) -> Void)? {
        didSet { flushPending() }
    }
    /// The screen should be cleared (a new shell after Reconnect).
    public var onReset: (() -> Void)?
    /// Seconds to wait for the first byte after TerminalOpen before giving up.
    public var openTimeout: TimeInterval = 15

    private let makeLink: () -> TerminalLink
    private var link: TerminalLink?
    private var cols = TerminalDefaults.cols
    private var rows = TerminalDefaults.rows
    private var opened = false
    private var pending: [Data] = []
    private var openTimer: Task<Void, Never>?

    public init(hostName: String, hostID: String = "", makeLink: @escaping () -> TerminalLink) {
        self.hostName = hostName
        self.hostID = hostID
        self.makeLink = makeLink
    }

    /// A real terminal-only session over the Worker for a paired host.
    public convenience init(host: TrustedPeer, identity: DeviceIdentity, api: APIClient, options: FHSessionOptions = FHSessionOptions()) {
        var opts = options
        opts.terminalOnly = true
        self.init(hostName: host.name, hostID: host.deviceID) {
            let transport = SignalingClient(hostID: host.deviceID, api: api)
            let s = ClientSession(host: host, identity: identity, transport: transport) {
                try await api.iceConfig(forceRelay: opts.forceRelay)
            }
            s.options = opts
            return ClientSessionTerminalLink(session: s)
        }
    }

    // MARK: lifecycle

    public func start() {
        guard link == nil else { return }
        let l = makeLink()
        l.onEvent = { [weak self, weak l] event in
            guard let self, let l, l === self.link else { return }
            self.handle(event)
        }
        link = l
        opened = false
        hasOutput = false
        title = ""
        state = .connecting("Finding \(hostName)…")
        SessionMetricsLog.record("terminal_connect", ["host_id": hostID])
        l.connect()
    }

    /// Ends the session (Done). The host hangs up the shell.
    public func end() {
        openTimer?.cancel()
        link?.end()
        link = nil
    }

    /// A new session and a new shell, after the old one exited or failed.
    public func restart() {
        end()
        pending.removeAll()
        onReset?()
        start()
    }

    /// ICE restart on the existing session (back from the background, network change).
    public func reconnect() { link?.reconnect() }

    // MARK: input

    /// Bytes from the terminal emulator (typing, paste, key sequences).
    public func send(_ bytes: Data) {
        guard opened, !bytes.isEmpty else { return }
        for m in Channel.terminalInputs(bytes) { link?.send(m) }
    }

    public func send(text: String) { send(Data(text.utf8)) }

    /// The terminal view's size in cells.
    public func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0, cols != self.cols || rows != self.rows else { return }
        self.cols = cols
        self.rows = rows
        if opened { link?.send(Channel.terminalResize(cols: cols, rows: rows)) }
    }

    // MARK: events

    private func handle(_ event: TerminalLinkEvent) {
        switch event {
        case .phase(let p): handlePhase(p)
        case .channelsOpen: openTerminal()
        case .message(let m): handleMessage(m)
        case .stats(let s): relayed = s.path == .relayed; route = s.route
        }
    }

    private func handlePhase(_ phase: ClientPhase) {
        switch phase {
        case .idle: break
        case .connecting(let s): if !state.isOver { state = .connecting(s) }
        case .live: if !state.isOver { state = hasOutput ? .live : .connecting("Opening terminal…") }
        case .reconnecting: if !state.isOver { state = .reconnecting }
        case .ended(let r):
            openTimer?.cancel()
            if !state.isOver { state = .exited(RemoteSessionModel.describe(r)) }
            link = nil
        case .failed(let s):
            openTimer?.cancel()
            if !state.isOver { state = .failed(s) }
            link = nil
        }
    }

    private func openTerminal() {
        guard !opened, !state.isOver else { return }
        opened = true
        link?.send(Channel.terminalOpen(cols: cols, rows: rows, term: TerminalDefaults.term))
        openTimer?.cancel()
        let timeout = openTimeout
        openTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
            guard let self, !Task.isCancelled, !self.hasOutput, !self.state.isOver else { return }
            Telemetry.error(.terminalFailed)
            self.state = .failed("\(self.hostName) didn't open a terminal. Update Farhand on that Mac to use Terminal.")
            self.end()
        }
    }

    private func handleMessage(_ m: FHChannelMessage) {
        switch m.kind {
        case .terminalOutput(let o)?:
            if !hasOutput {
                hasOutput = true
                Telemetry.feature(.terminalOpened)
                openTimer?.cancel()
                if !state.isOver { state = .live }
            }
            deliver(o.data)
        case .terminalExit(let e)?:
            openTimer?.cancel()
            state = .exited(Self.describe(e))
            link?.end()
            link = nil
        default:
            break
        }
    }

    private func deliver(_ data: Data) {
        if let onOutput, pending.isEmpty { onOutput(data) } else { pending.append(data) }
        flushPending()
    }

    private func flushPending() {
        guard let onOutput, !pending.isEmpty else { return }
        let all = pending
        pending.removeAll()
        for d in all { onOutput(d) }
    }

    static func describe(_ e: FHTerminalExit) -> String {
        if !e.reason.isEmpty { return e.reason }
        switch e.status {
        case 0: return "The shell exited."
        case 129: return "The shell was hung up."
        case let s where s > 128: return "The shell was stopped by signal \(s - 128)."
        default: return "The shell exited with status \(e.status)."
        }
    }
}

/// TerminalLink over a real terminal-only ClientSession.
@MainActor
public final class ClientSessionTerminalLink: NSObject, TerminalLink {
    public var onEvent: ((TerminalLinkEvent) -> Void)?
    public let session: ClientSession

    public init(session: ClientSession) {
        self.session = session
        super.init()
        session.delegateQueue = .main
        session.delegate = self
    }

    public func connect() { session.connect() }
    public func send(_ message: FHChannelMessage) { session.send(message) }
    public func end() { session.end() }
    public func reconnect() { session.reconnect() }
}

extension ClientSessionTerminalLink: ClientSessionDelegate {
    // ClientSession delivers on its delegateQueue, which is main.
    nonisolated public func client(_ session: ClientSession, didChange phase: ClientPhase) {
        MainActor.assumeIsolated { onEvent?(.phase(phase)) }
    }

    nonisolated public func client(_ session: ClientSession, didReceiveVideo track: RTCVideoTrack) {}

    nonisolated public func client(_ session: ClientSession, didReceive message: FHChannelMessage) {
        MainActor.assumeIsolated { onEvent?(.message(message)) }
    }

    nonisolated public func client(_ session: ClientSession, didUpdate stats: SessionStats) {
        MainActor.assumeIsolated { onEvent?(.stats(stats)) }
    }

    nonisolated public func clientChannelsDidOpen(_ session: ClientSession) {
        MainActor.assumeIsolated { onEvent?(.channelsOpen) }
    }
}
