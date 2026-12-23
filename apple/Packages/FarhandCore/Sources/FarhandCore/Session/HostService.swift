import Foundation
import os
@preconcurrency import WebRTC

/// What the Mac host app plugs in: screen capture and input injection.
public protocol HostMediaProvider: AnyObject {
    /// nil when hosting is possible; otherwise why not (missing permissions, paused).
    func hostingBlockedReason() -> FHRejectReason?
    func startVideo(quality: FHVideoQuality, clientIsPhone: Bool) async throws -> HostVideo
    func updateVideo(quality: FHVideoQuality, clientIsPhone: Bool) -> QualityProfile?
    func stopVideo()
    func handle(input: FHChannelMessage, options: FHSessionOptions)
    func releaseAllInput()
    /// The host's displays and which one is captured; nil if it can't switch displays.
    func displayList() -> FHDisplayList?
    /// Capture display `id` instead (from `displayList()`); unknown ids are ignored. The
    /// provider sends the new DisplayInfo/DisplayList itself once capture runs on it.
    func selectDisplay(_ id: UInt32)
    /// Whether clients may change the captured display's resolution (SetResolution).
    var allowsResolutionChange: Bool { get }
    /// Runs the captured display at `mode` (from `DisplayList.modes`; zero size = the
    /// owner's own) until the session ends. The provider sends DisplayInfo/DisplayList.
    func setResolution(_ mode: FHDisplayMode)
    /// Whether the Mac shows its lock screen (read about once a second during a screen
    /// session; clients offer to type the password when it is).
    var screenLocked: Bool { get }
    /// Whether `typeUnlock` works here (HostFeatures.unlock).
    var canTypeUnlock: Bool { get }
    /// An Unlock message: types `password` and Return into the lock screen. The provider
    /// checks that the lock screen is showing as it types and does nothing otherwise, so
    /// the password can't land in an app (S4). Never logged or kept.
    func typeUnlock(password: String)
    /// Whether the provider can stream an area of the display (zoom detail,
    /// HostFeatures.viewport).
    var supportsViewport: Bool { get }
    /// A client's SetViewport. The provider answers with ViewportApplied itself, also
    /// when it goes back to the whole display on its own.
    func setViewport(_ request: FHSetViewport)
    /// Whether the provider honours SessionOptions.after_session (HostFeatures.after_session).
    var supportsAfterSession: Bool { get }
    /// Whether the owner lets devices leave this Mac as it is after a session
    /// (HostFeatures.after_session_leave); without it LEAVE is taken as RESTORE.
    var allowsLeaveAfterSession: Bool { get }
    /// The client's choice for the screen session about to start (before `startVideo`).
    func setAfterSession(_ choice: FHAfterSession)
}

public extension HostMediaProvider {
    func displayList() -> FHDisplayList? { nil }
    func selectDisplay(_ id: UInt32) {}
    var allowsResolutionChange: Bool { false }
    func setResolution(_ mode: FHDisplayMode) {}
    var screenLocked: Bool { false }
    var canTypeUnlock: Bool { false }
    func typeUnlock(password: String) {}
    var supportsViewport: Bool { false }
    func setViewport(_ request: FHSetViewport) {}
    var supportsAfterSession: Bool { false }
    var allowsLeaveAfterSession: Bool { false }
    func setAfterSession(_ choice: FHAfterSession) {}
}

/// What the Mac host app plugs in for the privacy screen (README §6, Privacy screen): a
/// cover over the host's own screen, left out of the stream, so people near the Mac
/// can't watch the session.
public protocol HostPrivacyProvider: AnyObject {
    /// The owner's "Allow devices to hide this Mac's screen" setting (any queue).
    var privacyScreenAllowed: Bool { get }
    /// Shows the cover in `mode` naming `deviceName`, or removes it (`.off`). Calls `done`
    /// (on any queue) with the mode now showing: `.off` when it couldn't keep the cover
    /// out of the stream. A newer call wins over one still in flight.
    func setPrivacyScreen(_ mode: FHPrivacyScreen, deviceName: String, done: @escaping @Sendable (FHPrivacyScreen) -> Void)
}

/// What is copied on the host, for a client's FileRequest.
public enum HostCopiedItems: Sendable {
    case files([URL])
    case image(Data, mimeType: String)
    case text(String)
    case nothing
}

/// What the Mac host app plugs in for file transfer (README §6, Files).
public protocol HostFileProvider: AnyObject {
    /// nil when files may be sent and received; otherwise the reason shown to the user.
    func filesBlockedReason() -> String?
    /// Where received files are saved (~/Downloads).
    func incomingDirectory() -> URL?
    /// What is copied on this Mac right now.
    func copiedItems() -> HostCopiedItems
    /// A clipboard image from the client: put it on this Mac's clipboard.
    func setClipboard(data: Data, mimeType: String)
    /// Progress and results, on the session queue.
    func fileEvent(_ event: FileTransferEvent)
}

/// What the Mac host app plugs in for the shared clipboard (README §6, Shared clipboard):
/// text copied on this Mac goes to the client during a screen session that asked for it.
public protocol HostClipboardProvider: AnyObject {
    /// The owner's "Share clipboard with devices" setting. It covers every way the
    /// clipboard crosses, in both directions: with it off the host also refuses a client's
    /// Clipboard and clipboard images, and answers a FileRequest with files only (S1).
    var sharingAllowed: Bool { get }
    /// From now on, calls `copied` (on any queue) with each text copied on this Mac: only
    /// new copies, not what was copied before; never text the host put there itself (a
    /// client's Clipboard) or that a password manager marked concealed or transient.
    func startWatching(_ copied: @escaping @Sendable (String) -> Void)
    func stopWatching()
}

/// What the Mac host app plugs in for Terminal (README §6, Terminal): a shell on a
/// pseudo-terminal. Separate from `HostMediaProvider` because a terminal-only session
/// needs no capture and no Screen Recording permission.
public protocol HostTerminalProvider: AnyObject {
    /// nil when a terminal may be opened; otherwise the reason shown to the user
    /// (e.g. `TerminalDefaults.disabledReason`).
    func terminalBlockedReason() -> String?
    /// Starts the user's login shell on a `cols` x `rows` PTY. `events` may be called on
    /// any queue; `exit` is called once, after the last `output`, unless `terminate()`
    /// was called first.
    func openTerminal(cols: Int, rows: Int, term: String, events: HostTerminalEvents) throws -> HostTerminal
}

/// A running terminal. Methods may be called from any queue.
public protocol HostTerminal: AnyObject {
    func write(_ data: Data)
    func resize(cols: Int, rows: Int)
    /// Stops (or resumes) reading the PTY. While paused the shell blocks once the
    /// PTY buffer is full: that is the backpressure.
    func setReadingPaused(_ paused: Bool)
    /// Hangs up: SIGHUP to the shell's session, SIGKILL shortly after. No `exit` event follows.
    func terminate()
}

public struct HostTerminalEvents: Sendable {
    public var output: @Sendable (Data) -> Void
    public var exit: @Sendable (_ status: Int32, _ reason: String) -> Void

    public init(output: @escaping @Sendable (Data) -> Void, exit: @escaping @Sendable (Int32, String) -> Void) {
        self.output = output
        self.exit = exit
    }
}

public struct HostVideo {
    public var track: RTCVideoTrack
    public var display: FHDisplayInfo
    public var profile: QualityProfile

    public init(track: RTCVideoTrack, display: FHDisplayInfo, profile: QualityProfile) {
        self.track = track
        self.display = display
        self.profile = profile
    }
}

public enum HostSessionPhase: Equatable, Sendable {
    case idle
    case connecting(peer: TrustedPeer)
    case live(peer: TrustedPeer, since: Date)
}

/// A verified pairing request waiting for the user to type the code shown on
/// the other device. The code itself is deliberately not part of this value:
/// the host UI can't display it, so approval proves the user read it off the
/// requesting device (security review F-03).
public struct PendingPairing: Equatable, Sendable {
    /// Sanitized (see `PeerName`); safe to show.
    public var clientName: String
    public var clientID: String
    /// Human-readable platform, e.g. "iPhone or iPad".
    public var platform: String
    /// Short key fingerprint (first 16 hex digits of the device ID, grouped).
    public var fingerprint: String
    public var attemptsLeft: Int
    /// The last typed code didn't match.
    public var lastAttemptWrong: Bool

    public init(clientName: String, clientID: String, platform: String, fingerprint: String,
                attemptsLeft: Int, lastAttemptWrong: Bool = false) {
        self.clientName = clientName
        self.clientID = clientID
        self.platform = platform
        self.fingerprint = fingerprint
        self.attemptsLeft = attemptsLeft
        self.lastAttemptWrong = lastAttemptWrong
    }

    /// A device's short ID, as every screen shows it: the first 16 hex digits of its device
    /// ID (SHA-256 of the signing key), uppercase, in groups of four ("0123 4567 89AB CDEF").
    /// The same digits as ClientDirectory.fingerprint of the key, so both ends can compare.
    public static func fingerprint(deviceID: String) -> String {
        let hex = Array(deviceID.prefix(16).uppercased())
        return stride(from: 0, to: hex.count, by: 4).map { String(hex[$0..<min($0 + 4, hex.count)]) }.joined(separator: " ")
    }

    public static func platformName(_ p: FHPlatform) -> String {
        switch p {
        case .ios: "iPhone or iPad"
        case .macos: "Mac"
        case .windows: "Windows PC"
        case .web: "Web browser"
        case .android: "Android device"
        default: "Unknown device type"
        }
    }
}

public enum HostPairingPhase: Equatable, Sendable {
    case closed
    case showingCode(invite: PairingInvite, expires: Date)
    case confirming(PendingPairing)
    case finished(clientName: String)
    case failed(String)
}

public enum HostServiceError: Error, LocalizedError, Equatable {
    /// The device was removed from memory, but the change couldn't be saved, so it
    /// would be trusted again after a restart (it is re-applied once the store can
    /// write again, see `TrustStore.reloadIfKeyUnavailable()`).
    case revokeNotSaved

    public var errorDescription: String? {
        switch self {
        case .revokeNotSaved:
            "The device was removed, but Farhand couldn't save the change. It's blocked until Farhand quits; remove it again after unlocking your keychain."
        }
    }
}

public protocol HostServiceDelegate: AnyObject {
    func hostService(_ service: HostService, sessionDidChange phase: HostSessionPhase)
    func hostService(_ service: HostService, pairingDidChange phase: HostPairingPhase)
    func hostService(_ service: HostService, signalingDidChange state: SignalingState)
    /// Security log: a message that failed verification.
    func hostService(_ service: HostService, rejected error: PeerMessageError, from deviceID: String)
    /// A terminal was opened (true) or closed (false) in the current session.
    func hostService(_ service: HostService, terminalDidChange active: Bool)
}

public extension HostServiceDelegate {
    func hostService(_ service: HostService, terminalDidChange active: Bool) {}
}

/// The host side of Farhand, independent of capture/injection details:
/// stays in its room, runs QR pairing, verifies every signed offer, runs one
/// WebRTC session at a time and routes input to the media provider.
public final class HostService: NSObject, @unchecked Sendable {
    public let identity: DeviceIdentity
    public let trust: TrustStore
    public weak var delegate: HostServiceDelegate?
    public weak var media: HostMediaProvider?
    /// Terminal support; nil on hosts without it (TerminalOpen is then refused).
    public weak var terminals: HostTerminalProvider?
    /// File transfer support; nil on hosts without it (no HostFeatures.files).
    public weak var files: HostFileProvider?
    /// Shared clipboard support; nil on hosts without it (no HostFeatures.clipboard_sync).
    public weak var clipboard: HostClipboardProvider?
    /// Privacy screen support; nil on hosts without it (no HostFeatures.privacy_screen).
    public weak var privacy: HostPrivacyProvider?
    /// What covers this Mac's screen in the current session (queue; HostStatus.privacy_screen).
    private var privacyScreen: FHPrivacyScreen = .off
    /// Bumped by every SetPrivacyScreen and teardown: only the newest answer counts (queue).
    private var privacyRequest: UInt64 = 0
    /// The provider was asked for a cover this session, so teardown takes it away (queue).
    private var privacyAsked = false
    /// Whether `clipboard` is watching for the current session (queue).
    private var clipboardWatching = false
    /// The client was told once this session that the clipboard isn't shared (queue).
    private var clipboardRefusalSent = false
    /// When the last FileRequest was answered (queue).
    private var lastFileRequest: Date?
    /// A FileRequest closer than this to the last answered one is dropped: each one reads
    /// the pasteboard and may start sending files.
    public static var fileRequestInterval: TimeInterval = 1
    public static let clipboardDisabledReason = "Clipboard sharing is turned off on this Mac (Farhand Settings)."
    /// The current session's transfers (queue).
    private var transfer: FileTransfer?
    /// Forwards the session's UDP port on the router, so a client behind a carrier NAT
    /// can reach this Mac directly (step 3 of the fallback list: LAN, IPv6, router,
    /// relay). nil when the owner turned it off. Read on the session queue.
    public var portMapper: HostPortMapper? {
        get { pausedLock.withLock { _portMapper } }
        set { pausedLock.withLock { _portMapper = newValue } }
    }
    private var _portMapper: HostPortMapper?
    /// Mappings made for the current session, by internal port (queue).
    private var mappings: [UInt16: PortMapping] = [:]
    private var mappingRequested: Set<UInt16> = []
    public let queue = DispatchQueue(label: "farhand.host", qos: .userInteractive)
    /// Delegate callbacks are delivered here (main by default).
    public var delegateQueue: DispatchQueue = .main
    public var hostName: String
    public var apiBaseForInvites: String = ""
    /// Refuses new sessions while set. Read on the session queue at every async
    /// step of session setup, written from the app's main thread.
    public var paused: Bool {
        get { pausedLock.withLock { _paused } }
        set { pausedLock.withLock { _paused = newValue } }
    }
    private let pausedLock = NSLock()
    private var _paused = false

    private let api: APIClient?
    private let transport: SignalingTransport
    private let verifier: PeerMessageVerifier
    private let iceProvider: () async throws -> IceConfig
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "host")
    private let queueKey = DispatchSpecificKey<Bool>()

    // session state (queue)
    private var peerSession: PeerSession?
    private var sessionID = ""
    private var sessionPeer: TrustedPeer?
    private var sessionOptions = FHSessionOptions()
    private var clientIsPhone = false
    private var lastMoveSeq: UInt32?
    private var pendingRemoteCandidates: [FHIceCandidate] = []
    private var failTimer: DispatchWorkItem?
    /// Tears down a session that isn't live within `connectTimeout` (F-28).
    private var connectTimer: DispatchWorkItem?
    /// Bumped by every new offer and every teardown. A setup task carries the
    /// value it started with and gives up at its next step once it changes, so
    /// End, Pause, the hotkey and Revoke also stop a session that is still
    /// connecting (F-05).
    private var generation: UInt64 = 0
    /// Generation whose setup task last started screen capture. A superseded task
    /// only stops capture if no newer session has started its own (F-29).
    private var videoGeneration: UInt64?
    /// Capture starts run one after another so a superseded start can't finish
    /// after (and overwrite) a newer one.
    private var videoStartChain: Task<Void, Never>?
    /// Setup (offer accepted -> answer sent: /ice, capture start, SDP) must finish within
    /// this, or the session is torn down. Separate from `connectTimeout` so a slow
    /// /ice call or first capture start doesn't eat the time ICE needs.
    public static var setupTimeout: TimeInterval = 30
    /// A session that isn't live this long after the answer was sent is torn down (F-28).
    public static var connectTimeout: TimeInterval = 15
    /// Longest a session may spend recovering (link failed/disconnected, ICE restarts)
    /// before it ends. Counted from the first sign of trouble; further restart offers
    /// don't extend it, so a peer can't keep a dead session (capture, overlay) alive
    /// by sending restarts.
    public static var recoveryTimeout: TimeInterval = 45
    /// Set while the link is recovering; cleared once it is connected again.
    private var recoveryStartedAt: Date?
    /// Per-peer limits on signed offers (F-29): each new-session offer fetches /ice and
    /// starts capture, so a paired peer must not be able to loop them.
    private var sessionOfferThrottle = OfferThrottle(maxPerWindow: 6, minInterval: 1)
    private var restartOfferThrottle = OfferThrottle(maxPerWindow: 12, minInterval: 1)
    /// "Not paired" rejects are signed in answer to messages that didn't verify (F-18), so
    /// they are rare: two a minute per device, thirty a minute in all.
    private var unpairedRejectThrottle = OfferThrottle(maxPerWindow: 2, minInterval: 5, maxPeers: 256)
    private var unpairedRejectBudget = OfferThrottle(maxPerWindow: 30, minInterval: 0)
    private var trustObserver: NSObjectProtocol?
    /// When the last data-channel message arrived. Clients send a ping every second,
    /// so a long silence means the client is gone even if ICE hasn't noticed yet
    /// (a killed app sends no DTLS close, and ICE can take 30 s+ to call it failed).
    private var lastInbound = Date()
    private var heartbeatSeen = false
    /// Silence after which a heartbeat-capable client is treated as gone.
    public static var livenessTimeout: TimeInterval = 12
    private var statsTimer: DispatchSourceTimer?
    /// The HostStatus last sent this session; a new one goes out only when it changes.
    private var sentStatus: FHHostStatus?
    /// session_quality for the current session; nil once reported (queue).
    private var quality: SessionQualityCollector?
    /// The session's terminal, if one is open (queue).
    private var terminal: HostTerminal?
    /// Polls the send buffer while terminal reads are paused for backpressure.
    private var terminalDrainTimer: DispatchSourceTimer?
    /// Terminal output stops being read above this many queued bytes and resumes below the low mark.
    public static var terminalHighWater: UInt64 = 1 << 20
    public static var terminalLowWater: UInt64 = 256 * 1024

    // pairing state (queue)
    private var inviteSecret: Data?
    private var pairingExpiry: Date?
    private var pendingClient: FHDeviceInfo?
    private var pendingClientNonce: Data?
    /// What ties the challenge and the result to the pending request (F-17): SHA-256 of
    /// its signed body, and the nonce this host answered it with.
    private var pendingRequestHash: Data?
    private var pendingHostNonce: Data?
    private var pendingSAS: String?
    private var codeAttemptsLeft = 0
    /// Approval was accepted and the server registration is in flight.
    private var approving = false
    /// Asks the person at this Mac to prove it's them (Touch ID or the Mac's password)
    /// before a pairing is approved while a device is in control: the device in control
    /// can click and type, but can't do that (S2). Calls back on any queue. nil skips the
    /// check (tests, and Debug builds, which the end-to-end suite drives without a person).
    public var confirmOwner: ((_ done: @escaping @Sendable (Bool) -> Void) -> Void)?
    public static let pairingWhileControlledMessage = "A device can't be paired while this Mac is being controlled. End the session, then start again with a new code."
    private var pairingTimer: DispatchWorkItem?
    /// Wrong codes allowed before the pairing attempt is abandoned.
    public static let maxCodeAttempts = 3
    /// How long a pairing invite (QR / link) stays valid (F-03, F-04). Short, because
    /// anyone who sees the code in that time can request pairing.
    public static var inviteTTLSeconds: UInt32 = 120
    /// A request that arrives late in the invite's life gets at least this long for
    /// the user to type the code; the server window stays open so the result arrives.
    public static var confirmationTTLSeconds: UInt32 = 120

    public private(set) var sessionPhase: HostSessionPhase = .idle {
        didSet {
            guard sessionPhase != oldValue else { return }
            let p = sessionPhase
            delegateQueue.async { self.delegate?.hostService(self, sessionDidChange: p) }
        }
    }

    public private(set) var pairingPhase: HostPairingPhase = .closed {
        didSet {
            guard pairingPhase != oldValue else { return }
            let p = pairingPhase
            delegateQueue.async { self.delegate?.hostService(self, pairingDidChange: p) }
        }
    }

    /// Latest stats of the live session (refreshed every second).
    public private(set) var lastStats = SessionStats()

    /// The current session is terminal-only (set before the phase leaves `.idle`); for
    /// the host app's session history.
    public private(set) var sessionIsTerminalOnly = false

    public init(identity: DeviceIdentity, trust: TrustStore, transport: SignalingTransport, api: APIClient?,
                hostName: String, iceProvider: @escaping () async throws -> IceConfig) {
        self.identity = identity
        self.trust = trust
        self.transport = transport
        self.api = api
        self.hostName = hostName
        self.iceProvider = iceProvider
        // The replay cache starts now, so nothing signed before now is accepted (F-19).
        self.verifier = PeerMessageVerifier(receiverID: identity.deviceID, notBeforeMs: Clock.nowMs)
        super.init()
        queue.setSpecific(key: queueKey, value: true)
        transport.transportDelegate = self
        // However a peer leaves the trust list, its session (live or connecting) ends.
        trustObserver = NotificationCenter.default.addObserver(forName: TrustStore.didChange, object: trust, queue: nil) { [weak self] _ in
            self?.queue.async { self?.enforceTrustLocked() }
        }
    }

    deinit {
        if let trustObserver { NotificationCenter.default.removeObserver(trustObserver) }
    }

    public func start() { transport.start() }

    var transportStateForTests: SignalingState { transport.state }

    public func stop() {
        endSession(reason: .user)
        transport.stop()
    }

    public func reconnectSignaling() { transport.reconnectNow() }

    // MARK: - Pairing

    /// Shows a fresh QR invite and opens the server-side pairing window.
    public func openPairing(ttlSeconds: UInt32 = HostService.inviteTTLSeconds) {
        queue.async { self.openPairingLocked(ttlSeconds: ttlSeconds) }
    }

    /// Must run on `queue`. Callers already on the queue use this directly, so a
    /// `closePairing()` queued right behind them can't be overtaken by a reopen.
    private func openPairingLocked(ttlSeconds: UInt32 = HostService.inviteTTLSeconds) {
        clearPendingLocked()
        guard !refusePairingWhileControlledLocked() else { return }
        issueInviteLocked(ttlSeconds: ttlSeconds)
    }

    /// A device is connecting or in control (queue).
    private var controlledLocked: Bool { sessionPeer != nil || peerSession != nil }

    /// No new invite while a device is in control (S2, F-27): whoever controls this Mac
    /// could otherwise open the pairing window from the menu and add a device of their
    /// own. Injected clicks can't be told apart inside a menu, so the rule is about the
    /// session, not about where the click came from. A pairing already under way when a
    /// session starts carries on (its window is left out of the stream, it ignores
    /// injected input, and approving it needs `confirmOwner`). True if it refused.
    private func refusePairingWhileControlledLocked() -> Bool {
        guard controlledLocked else { return false }
        pairingTimer?.cancel()
        inviteSecret = nil
        transport.setPairingWindow(ttlSeconds: 0)
        pairingPhase = .failed(Self.pairingWhileControlledMessage)
        return true
    }

    /// New secret, fresh window and timer, and a `.showingCode` phase for it.
    @discardableResult
    private func issueInviteLocked(ttlSeconds: UInt32) -> PairingInvite {
        let secret = Data.random(16)
        inviteSecret = secret
        let invite = PairingInvite(hostDeviceID: identity.deviceID, hostEd25519: identity.ed25519Public,
                                   hostX25519: identity.x25519Public, inviteSecret: secret, hostName: hostName,
                                   apiBase: apiBaseForInvites, bindsCeremony: true)
        let expiry = Date().addingTimeInterval(TimeInterval(ttlSeconds))
        setWindowLocked(expiry: expiry)
        pairingPhase = .showingCode(invite: invite, expires: expiry)
        return invite
    }

    /// Opens (or extends) the server window until `expiry` for the current secret, and
    /// arms the local timer that ends the attempt then.
    private func setWindowLocked(expiry: Date) {
        pairingExpiry = expiry
        let ttl = UInt32(max(1, expiry.timeIntervalSinceNow.rounded(.up)))
        transport.setPairingWindow(ttlSeconds: ttl, windowToken: inviteSecret.map(PairingInvite.windowToken(for:)) ?? Data())
        pairingTimer?.cancel()
        let t = DispatchWorkItem { [weak self] in self?.expirePairingLocked() }
        pairingTimer = t
        queue.asyncAfter(deadline: .now() + .seconds(Int(ttl)), execute: t)
    }

    /// Replaces the invite on screen with a new one and hands it to `completion` (on
    /// the delegate queue). Used by "Copy link" (security review F-04): the copied link
    /// is then the only valid one, a photo of the earlier QR is useless, and the copy
    /// expires with the fresh window. Does nothing unless an invite is showing.
    public func rotateInvite(_ completion: @escaping @Sendable (PairingInvite) -> Void) {
        queue.async {
            guard case .showingCode = self.pairingPhase, !self.refusePairingWhileControlledLocked() else { return }
            let invite = self.issueInviteLocked(ttlSeconds: Self.inviteTTLSeconds)
            self.delegateQueue.async { completion(invite) }
        }
    }

    public func closePairing() {
        queue.async { self.closePairingLocked() }
    }

    /// The invite (or a pending confirmation) ran out of time: tell the waiting
    /// device no, and say so instead of silently going back to "closed".
    private func expirePairingLocked() {
        let expired: Bool
        switch pairingPhase {
        case .showingCode, .confirming: expired = true
        default: expired = false
        }
        // Approval already accepted and the server call is in flight: its result decides.
        if approving { return }
        if let client = pendingClient { sendPairResult(to: client, approved: false) }
        closePairingLocked()
        if expired { pairingPhase = .failed("The pairing code expired. Start again with a new code.") }
    }

    private func closePairingLocked() {
        pairingTimer?.cancel()
        inviteSecret = nil
        clearPendingLocked()
        transport.setPairingWindow(ttlSeconds: 0)
        if case .finished = pairingPhase { return }
        pairingPhase = .closed
    }

    private func clearPendingLocked() {
        pendingClient = nil
        pendingClientNonce = nil
        pendingRequestHash = nil
        pendingHostNonce = nil
        pendingSAS = nil
        codeAttemptsLeft = 0
        approving = false
    }

    /// The user typed the code shown on the requesting device. Pairing is
    /// approved only if it matches the SAS this host derived for that request;
    /// there is no way to approve without it (security review F-03). After
    /// `maxCodeAttempts` wrong codes the attempt is abandoned.
    public func approvePairing(code: String) {
        queue.async {
            guard let client = self.pendingClient, let sas = self.pendingSAS, !self.approving,
                  case .confirming(var pending) = self.pairingPhase else { return }
            guard Self.codesMatch(code, sas) else {
                self.codeAttemptsLeft -= 1
                if self.codeAttemptsLeft <= 0 {
                    self.abortPairingLocked(client: client, message: "The code was entered incorrectly too many times, so pairing was cancelled. Start again with a new code.")
                } else {
                    pending.attemptsLeft = self.codeAttemptsLeft
                    pending.lastAttemptWrong = true
                    self.pairingPhase = .confirming(pending)
                }
                return
            }
            self.approving = true
            // With a device in control, only after the person at this Mac proved it's them.
            if self.controlledLocked, let confirm = self.confirmOwner {
                confirm { ok in self.queue.async { self.ownerAnswered(ok, for: client) } }
            } else {
                self.registerPairingLocked(client)
            }
        }
    }

    private func ownerAnswered(_ ok: Bool, for client: FHDeviceInfo) {
        guard approving, pendingClient?.deviceID == client.deviceID, case .confirming(var pending) = pairingPhase else { return }
        if ok { return registerPairingLocked(client) }
        approving = false
        // The timer may have fired while the question was up (it waits for an approval in flight).
        if let expiry = pairingExpiry, expiry <= Date() { return expirePairingLocked() }
        pending.lastAttemptWrong = false
        pairingPhase = .confirming(pending)
    }

    /// The code matched (and the owner check passed): register with the server, then trust.
    private func registerPairingLocked(_ client: FHDeviceInfo) {
        // Pairing it again supersedes a revoke the server never heard of (F-22): a late
        // retry must not delete the pairing made now.
        trust.setFlag(Self.pendingRevokePrefix + client.deviceID, false)
        Task {
            do {
                try await self.api?.addPairing(client: client)
                self.queue.async {
                    // Aborted (second request, window closed) while the server call ran.
                    guard self.approving, self.pendingClient?.deviceID == client.deviceID else {
                        Task { try? await self.api?.revokePairing(clientID: client.deviceID) }
                        return
                    }
                    self.finishPairing(client: client, approved: true)
                }
            } catch {
                self.queue.async {
                    guard self.approving, self.pendingClient?.deviceID == client.deviceID else { return }
                    self.abortPairingLocked(client: client, message: "Couldn't register the pairing: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Typed code vs SAS: digits only (spaces and dashes ignored), compared in constant time.
    static func codesMatch(_ typed: String, _ sas: String) -> Bool {
        let a = Array(typed.unicodeScalars.filter { ("0"..."9").contains($0) }.map { UInt8($0.value) })
        let b = Array(sas.utf8)
        guard a.count == b.count, !b.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    public func rejectPairing() {
        queue.async {
            guard let client = self.pendingClient, !self.approving else { return }
            self.finishPairing(client: client, approved: false)
        }
    }

    private func sendPairResult(to client: FHDeviceInfo, approved: Bool) {
        var body = FHPairResultBody()
        body.hostDeviceID = identity.deviceID
        body.clientDeviceID = client.deviceID
        body.approved = approved
        body.hostName = hostName
        // Bound to the request it answers, so it can't be replayed into another ceremony (F-17).
        if pendingClient?.deviceID == client.deviceID {
            body.requestHash = pendingRequestHash ?? Data()
            body.hostNonce = pendingHostNonce ?? Data()
        }
        if let result = try? PairingCrypto.signResult(body, identity: identity) {
            var m = FHPairingMessage()
            m.result = result
            transport.sendPairing(to: client.deviceID, m)
        }
    }

    /// Must run on `queue`.
    private func finishPairing(client: FHDeviceInfo, approved: Bool) {
        if approved {
            let name = PeerName.sanitize(client.name)
            // Trust first: if the store refuses (keychain locked, write failed) the device
            // must not be told it's paired, and the server pairing is undone best-effort.
            guard trust.add(TrustedPeer(deviceID: client.deviceID, ed25519: client.keys.ed25519, x25519: client.keys.x25519,
                                        name: name, platform: client.platform.rawValue)) else {
                Task { try? await self.api?.revokePairing(clientID: client.deviceID) }
                abortPairingLocked(client: client, message: trust.problem?.message
                                   ?? "Couldn't save the paired device, so pairing was cancelled. Start again with a new code.")
                return
            }
            sendPairResult(to: client, approved: true)
            clearPendingLocked()
            // One invite, one pairing: the secret is rotated by closing the window.
            pairingTimer?.cancel()
            inviteSecret = nil
            transport.setPairingWindow(ttlSeconds: 0)
            pairingPhase = .finished(clientName: name)
        } else {
            sendPairResult(to: client, approved: false)
            // Synchronously, not via openPairing(): a closePairing() already queued behind
            // us (the window being dismissed) must win, or a fresh invite and server window
            // would reopen with no UI showing them.
            openPairingLocked()
        }
    }

    /// Ends the attempt without trusting anyone: the pending device is told no,
    /// the invite secret is destroyed and the window closes, so the user has to
    /// start over with a fresh code.
    private func abortPairingLocked(client: FHDeviceInfo, message: String) {
        sendPairResult(to: client, approved: false)
        pairingTimer?.cancel()
        inviteSecret = nil
        clearPendingLocked()
        transport.setPairingWindow(ttlSeconds: 0)
        pairingPhase = .failed(message)
    }

    private func handlePairing(_ relay: FHPairingRelay) {
        guard case .request(let req)? = relay.message.kind, let secret = inviteSecret else { return }
        do {
            let body = try PairingCrypto.verifyRequest(req, inviteSecret: secret, hostDeviceID: identity.deviceID)
            guard body.client.deviceID == relay.fromDeviceID else { throw PairingError.deviceIDMismatch }
            if let pending = pendingClient {
                // The same request delivered twice is harmless.
                if pending.deviceID == body.client.deviceID, pendingClientNonce == body.clientNonce { return }
                // Two valid requests for one invite: someone else holds the secret. Don't
                // let either one own the confirmation dialog (security review F-03).
                log.error("second pairing request during confirmation; aborting")
                abortPairingLocked(client: pending, message: "Another device tried to pair with this code at the same time, so pairing was cancelled. If you only scanned the code with one device, someone else may have seen it. Start again with a new code.")
                return
            }
            let hostNonce = Data.random(16)
            var cb = FHPairChallengeBody()
            cb.hostDeviceID = identity.deviceID
            cb.clientDeviceID = body.client.deviceID
            cb.hostNonce = hostNonce
            let requestHash = PairingCrypto.requestHash(req.body)
            cb.requestHash = requestHash
            var m = FHPairingMessage()
            m.challenge = try PairingCrypto.signChallenge(cb, identity: identity)
            transport.sendPairing(to: body.client.deviceID, m)
            let shared = try identity.sharedSecret(with: body.client.keys.x25519)
            let sas = PairingCrypto.sas(sharedSecret: shared, inviteSecret: secret, hostEd25519: identity.ed25519Public,
                                        clientEd25519: body.client.keys.ed25519, hostNonce: hostNonce, clientNonce: body.clientNonce)
            pendingClient = body.client
            pendingClientNonce = body.clientNonce
            pendingRequestHash = requestHash
            pendingHostNonce = hostNonce
            pendingSAS = sas
            codeAttemptsLeft = Self.maxCodeAttempts
            // A request late in the invite's life still gets time for the user to type the
            // code, and the server window stays open so the result reaches the device.
            let minimum = Date().addingTimeInterval(TimeInterval(Self.confirmationTTLSeconds))
            if (pairingExpiry ?? .distantPast) < minimum { setWindowLocked(expiry: minimum) }
            pairingPhase = .confirming(PendingPairing(clientName: PeerName.sanitize(body.client.name), clientID: body.client.deviceID,
                                                      platform: PendingPairing.platformName(body.client.platform),
                                                      fingerprint: PendingPairing.fingerprint(deviceID: body.client.deviceID),
                                                      attemptsLeft: Self.maxCodeAttempts))
        } catch {
            log.error("pair request rejected: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Revocation

    /// Removes a paired client locally and on the server, ending its session if live.
    /// Throws `HostServiceError.revokeNotSaved` if the local removal couldn't be saved
    /// (it still applies in memory and the server call is still made), else the
    /// server's error, if any. A server call that fails is remembered and retried
    /// (`retryPendingRevokes`); the local removal never waits for it.
    public func revoke(_ deviceID: String) async throws {
        let saved = trust.remove(deviceID)
        queue.async {
            if self.sessionPeer?.deviceID == deviceID { self.endSessionLocked(reason: .revoked) }
        }
        var serverError: Error?
        if let api {
            // On record before the call, so quitting in the middle doesn't lose it.
            trust.setFlag(Self.pendingRevokePrefix + deviceID, true)
            do {
                try await api.revokePairing(clientID: deviceID)
                trust.setFlag(Self.pendingRevokePrefix + deviceID, false)
            } catch { serverError = error }
        }
        if !saved { throw HostServiceError.revokeNotSaved }
        if let serverError { throw serverError }
    }

    /// Trust-store flags (HMAC-protected, like the list itself) naming the devices whose
    /// server-side revoke hasn't succeeded yet (security review F-22).
    static let pendingRevokePrefix = "revoke.pending."

    /// Devices revoked here that the server hasn't been told about yet.
    public var pendingRevokes: [String] {
        trust.flagNames(withPrefix: Self.pendingRevokePrefix).map { String($0.dropFirst(Self.pendingRevokePrefix.count)) }
    }

    /// Tells the server about revokes it missed (it was unreachable). Runs whenever
    /// signaling connects, which covers launch and every reconnect. Stops at the first
    /// failure and tries again at the next connect. A device that was paired again
    /// meanwhile is left alone. Returns how many are still pending.
    @discardableResult
    public func retryPendingRevokes() async -> Int {
        guard let api else { return 0 }
        for id in pendingRevokes {
            let flag = Self.pendingRevokePrefix + id
            // Paired again since (its new server pairing must stay), or not a device ID.
            guard trust.peer(id) == nil, id.count == 32, id.allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
                trust.setFlag(flag, false)
                continue
            }
            do {
                try await api.revokePairing(clientID: id)
                trust.setFlag(flag, false)
                log.notice("server-side revoke of \(id.prefix(8), privacy: .public) caught up")
            } catch {
                log.error("server-side revoke still pending: \(String(describing: error), privacy: .public)")
                break
            }
        }
        return pendingRevokes.count
    }

    // MARK: - Sessions

    /// Ends the live session immediately (End button, hotkey, pause).
    /// `message`: why, in words the client shows (for `.error`).
    public func endSession(reason: FHEndReason, message: String = "") {
        queue.async { self.endSessionLocked(reason: reason, message: message) }
    }

    /// Synchronous variant for the global hotkey: returns once the stream is stopped.
    public func endSessionNow(reason: FHEndReason) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            endSessionLocked(reason: reason)
        } else {
            queue.sync { endSessionLocked(reason: reason) }
        }
    }


    /// Ends the current session, live or still connecting. Every stop path
    /// (End, hotkey, Pause, Revoke, stop(), timeouts) comes through here, so it
    /// must work before a PeerSession exists too (security review F-05).
    /// `notify: false` when the peer was already sent a reject for this session.
    private func endSessionLocked(reason: FHEndReason, notify: Bool = true, telemetry: TelemetryEndReason? = nil, message: String = "") {
        // Invalidate any setup task still in flight, even if nothing else is set yet.
        generation &+= 1
        if let q = quality {
            quality = nil
            for e in q.events(endReason: telemetry ?? TelemetryEndReason(local: reason)) { Telemetry.record(e) }
            Telemetry.flushSoon()
        }
        failTimer?.cancel()
        failTimer = nil
        recoveryStartedAt = nil
        connectTimer?.cancel()
        connectTimer = nil
        statsTimer?.cancel()
        statsTimer = nil
        sentStatus = nil
        clipboardRefusalSent = false
        lastFileRequest = nil
        pendingRemoteCandidates.removeAll()
        if !mappings.isEmpty || !mappingRequested.isEmpty { portMapper?.releaseAll() }
        mappings.removeAll()
        mappingRequested.removeAll()
        // Every stop path (End, hotkey, Pause, Revoke, replaced, timeouts) hangs up the shell
        // and drops unfinished transfers (their partial files are deleted).
        closeTerminalLocked()
        transfer?.close()
        transfer = nil
        clearPrivacyLocked()
        guard peerSession != nil || sessionPeer != nil || !sessionID.isEmpty else { return }
        if let ps = peerSession {
            if notify { ps.send(Channel.end(reason, message: message)) }
            ps.close()
        }
        if notify, let peer = sessionPeer { sendSigned(to: peer.deviceID, .end(Self.end(reason, message: message))) }
        peerSession = nil
        media?.releaseAllInput()
        // Also stops a capture whose start already finished; one still starting
        // is stopped by its setup task when it sees the generation changed.
        media?.stopVideo()
        sessionPeer = nil
        sessionID = ""
        sessionOptions = FHSessionOptions()
        updateClipboardWatchLocked()
        lastMoveSeq = nil
        heartbeatSeen = false
        sessionPhase = .idle
    }

    /// Why a session for `deviceID` may not run right now, or nil if it may. A
    /// terminal-only session needs neither capture nor injection, so the media
    /// provider's permission checks don't apply to it.
    private func admissionBlockLocked(_ deviceID: String, terminalOnly: Bool) -> FHRejectReason? {
        if trust.peer(deviceID) == nil { return .notPaired }
        if paused { return .hostPaused }
        if terminalOnly { return nil }
        return media?.hostingBlockedReason()
    }

    /// Checked at every async step of session setup: false if the setup task for
    /// `gen` must stop. A superseded task cleans up the capture it started; a
    /// current one that is no longer allowed (revoked, paused, permissions) is
    /// rejected and torn down.
    private func setupMayContinueLocked(_ gen: UInt64, peer: TrustedPeer) -> Bool {
        guard generation == gen else {
            if videoGeneration == gen {
                media?.stopVideo()
                videoGeneration = nil
            }
            return false
        }
        if let block = admissionBlockLocked(peer.deviceID, terminalOnly: sessionOptions.terminalOnly) {
            reject(peer.deviceID, session: sessionID, block)
            endSessionLocked(reason: block == .notPaired ? .revoked : block == .hostPaused ? .hostPaused : .error, notify: false)
            return false
        }
        return true
    }

    /// Ends the session if its peer has been removed from the trust store.
    private func enforceTrustLocked() {
        guard let peer = sessionPeer, trust.peer(peer.deviceID) == nil else { return }
        endSessionLocked(reason: .revoked)
    }

    /// Ends the session for `gen` unless it is live `seconds` from now. Armed with
    /// `setupTimeout` when the offer is accepted and re-armed with `connectTimeout`
    /// when the answer goes out.
    private func armConnectDeadline(_ gen: UInt64, seconds: TimeInterval) {
        connectTimer?.cancel()
        let t = DispatchWorkItem { [weak self] in
            guard let self, self.generation == gen else { return }
            if case .live = self.sessionPhase { return }
            self.log.error("session not live in time (\(seconds, privacy: .public) s); ending")
            Telemetry.error(.iceFailed)
            self.endSessionLocked(reason: .error, telemetry: .timeout, message: EndMessage.setupTimeout)
        }
        connectTimer = t
        queue.asyncAfter(deadline: .now() + seconds, execute: t)
    }

    /// Starts (or continues) the recovery window and arms the timer that ends the
    /// session at its end, unless the link is connected by then. The deadline is fixed
    /// by the first sign of trouble; calling this again never pushes it out.
    private func armRecoveryDeadline(_ ps: PeerSession) {
        let now = Date()
        let started = recoveryStartedAt ?? now
        recoveryStartedAt = started
        let gen = generation
        failTimer?.cancel()
        let t = DispatchWorkItem { [weak self] in
            guard let self, self.generation == gen, self.peerSession === ps else { return }
            self.failTimer = nil
            if ps.isConnected {
                // Never actually lost (e.g. a restart over a working link). Liveness takes over again.
                self.recoveryStartedAt = nil
                return
            }
            self.log.info("link not recovered within \(Self.recoveryTimeout, privacy: .public) s; ending session")
            self.endSessionLocked(reason: .error, telemetry: .network, message: EndMessage.linkLost)
        }
        failTimer = t
        let remaining = max(0, started.addingTimeInterval(Self.recoveryTimeout).timeIntervalSince(now))
        queue.asyncAfter(deadline: .now() + remaining, execute: t)
    }

    private static func end(_ r: FHEndReason, message: String = "") -> FHSessionEnd {
        var e = FHSessionEnd()
        e.reason = r
        e.message = message
        return e
    }

    private func sendSigned(to deviceID: String, _ kind: FHPeerMessageBody.OneOf_Kind, session: String? = nil) {
        let body = PeerMessages.body(from: identity.deviceID, to: deviceID, sessionID: session ?? sessionID, kind: kind)
        guard let wire = try? PeerMessages.sign(body, with: identity) else { return }
        transport.relay(to: deviceID, payload: wire)
    }

    private func reject(_ deviceID: String, session: String, _ reason: FHRejectReason, _ msg: String = "") {
        var r = FHSessionReject()
        r.reason = reason
        r.message = msg
        sendSigned(to: deviceID, .reject(r), session: session)
    }

    private func handleRelay(_ relay: FHRelay) {
        let result = verifier.verify(relay.payload) { [trust] id in trust.key(for: id) }
        let body: FHPeerMessageBody
        switch result {
        case .failure(let err):
            log.error("rejected peer message from \(relay.fromDeviceID, privacy: .public): \(err.code, privacy: .public)")
            delegateQueue.async { self.delegate?.hostService(self, rejected: err, from: relay.fromDeviceID) }
            if err == .unknownSender { rejectUnpairedLocked(relay) }
            return
        case .success(let b):
            body = b
        }
        // The signed sender must match the server-stamped sender.
        guard body.fromDeviceID == relay.fromDeviceID, let peer = trust.peer(body.fromDeviceID) else { return }
        // Session ids are 32 hex digits; never empty, never a wildcard (F-19).
        guard SessionID.isValid(body.sessionID) else {
            log.error("dropped a peer message with a malformed session id")
            return
        }

        switch body.kind {
        case .offer(let offer)?:
            handleOffer(offer, body: body, peer: peer)
        case .ice(let c)?:
            guard body.sessionID == sessionID, sessionPeer?.deviceID == peer.deviceID else { return }
            // Candidates can arrive while the peer connection is still being built.
            if let ps = peerSession { ps.addRemoteCandidate(c) }
            else if pendingRemoteCandidates.count < ChannelLimits.maxPendingCandidates { pendingRemoteCandidates.append(c) }
        case .end?:
            // Only the session's own peer can end it, like `.ice` above (F-19).
            guard body.sessionID == sessionID, sessionPeer?.deviceID == peer.deviceID else { return }
            endSessionLocked(reason: .user, telemetry: .peer)
        default:
            break
        }
    }

    /// An offer from a device this Mac doesn't trust, although the server let it into the
    /// room (this Mac's list was reset, or the server is wrong). It is told "not paired" so
    /// its user sees why, in a reject that names that offer's own session id: it ends that
    /// one attempt and nothing else, where the empty id sent before 0.1.11 worked as a
    /// wildcard a client took for any session (F-18). The offer isn't verified (there is no
    /// key to verify it with), so nothing in it is trusted: the answer goes to the sender the
    /// server authenticated, says nothing but "not paired", and is rate limited.
    private func rejectUnpairedLocked(_ relay: FHRelay) {
        guard DeviceID.isValid(relay.fromDeviceID),
              let env = try? FHSignedPeerMessage(serializedBytes: relay.payload),
              let body = try? FHPeerMessageBody(serializedBytes: env.body),
              case .offer? = body.kind, body.fromDeviceID == relay.fromDeviceID, body.toDeviceID == identity.deviceID,
              SessionID.isValid(body.sessionID),
              unpairedRejectThrottle.allow(relay.fromDeviceID), unpairedRejectBudget.allow("") else { return }
        reject(relay.fromDeviceID, session: body.sessionID, .notPaired)
    }

    /// After an ICE restart the client needs a keyframe on the new path, and its own
    /// request may be stuck behind the data channel's retransmission backoff on the old
    /// one. Send keyframes while the new path comes up.
    private func sendKeyframesAfterRestartLocked(_ gen: UInt64) {
        for delay in Self.restartKeyframeDelays {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.generation == gen, self.peerSession != nil else { return }
                KeyframeRequests.request()
            }
        }
    }

    /// Seconds after the restart answer; ICE on a new path typically connects in 0.2–2 s.
    static let restartKeyframeDelays: [TimeInterval] = [0.3, 1, 2, 3.5]

    /// The device renamed itself (`SessionOptions.client_name`, in its signed offer, so it
    /// can only rename itself): keep the new name. Unchanged if empty, the same, or unsaved.
    private func renamedLocked(_ peer: TrustedPeer, to raw: String) -> TrustedPeer {
        guard !raw.isEmpty else { return peer }
        let name = PeerName.sanitize(raw)
        guard name != peer.name else { return peer }
        var renamed = peer
        renamed.name = name
        guard trust.add(renamed) else { return peer }
        log.info("device \(peer.deviceID.prefix(8), privacy: .public) renamed itself")
        return renamed
    }

    private func handleOffer(_ offer: FHSessionOffer, body: FHPeerMessageBody, peer offeringPeer: TrustedPeer) {
        var peer = offeringPeer
        // ICE restart for the current session: renegotiate on the same connection.
        if offer.iceRestart, body.sessionID == sessionID, sessionPeer?.deviceID == peer.deviceID, let ps = peerSession {
            // Rate-limited per peer (F-29); an excess restart is simply ignored.
            guard restartOfferThrottle.allow(peer.deviceID) else {
                log.error("ice restart offer from \(peer.deviceID, privacy: .public) throttled")
                return
            }
            let sid = sessionID
            let gen = generation
            // The restart must complete inside the recovery window, which a restart
            // never extends (F-28): repeated restarts can't keep a dead session alive,
            // and `lastInbound` is not refreshed, so liveness still applies afterwards.
            armRecoveryDeadline(ps)
            Task {
                do {
                    let sdp = try await ps.answer(offerSDP: offer.sdp)
                    self.queue.async {
                        guard self.setupMayContinueLocked(gen, peer: peer) else { return }
                        var a = FHSessionAnswer()
                        a.sdp = sdp
                        self.sendSigned(to: peer.deviceID, .answer(a), session: sid)
                        self.sendKeyframesAfterRestartLocked(gen)
                    }
                } catch {
                    self.log.error("ice restart answer failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return
        }
        if let block = admissionBlockLocked(peer.deviceID, terminalOnly: offer.options.terminalOnly) {
            if block == .permissionsMissing { Telemetry.error(.permissionMissing) }
            return reject(peer.deviceID, session: body.sessionID, block)
        }
        // Each new-session offer costs an /ice call and a capture start: rate-limited per peer (F-29).
        guard sessionOfferThrottle.allow(peer.deviceID) else {
            log.error("session offer from \(peer.deviceID, privacy: .public) throttled")
            return reject(peer.deviceID, session: body.sessionID, .busy, "Too many connection attempts. Try again in a minute.")
        }
        if peerSession != nil || sessionPeer != nil || !sessionID.isEmpty { endSessionLocked(reason: .replaced) }
        peer = renamedLocked(peer, to: offer.options.clientName)

        generation &+= 1
        let gen = generation
        sessionID = body.sessionID
        sessionPeer = peer
        pendingRemoteCandidates.removeAll()
        sessionOptions = offer.options
        sessionIsTerminalOnly = offer.options.terminalOnly
        clientIsPhone = peer.platform == FHPlatform.ios.rawValue || peer.platform == FHPlatform.android.rawValue
        sessionPhase = .connecting(peer: peer)
        quality = SessionQualityCollector(role: .host, peerPlatform: TelemetryPeerPlatform(fhPlatform: peer.platform),
                                          kind: offer.options.terminalOnly ? .terminal : .screen,
                                          network: NetworkTypeMonitor.shared.current.sessionNetwork)
        armConnectDeadline(gen, seconds: Self.setupTimeout)
        let sid = sessionID
        let isPhone = clientIsPhone
        debugLog("host offer accepted gen=\(gen) from \(peer.deviceID.prefix(8))")
        Task {
            var captureStarting = false
            do {
                var ice = try await self.iceProvider()
                debugLog("host gen=\(gen) ice ok (\(ice.servers.count) servers)")
                if offer.options.forceRelay { ice.forceRelay = true }
                let video: HostVideo?
                if offer.options.terminalOnly {
                    // Terminal-only: no capture, no video track, no Screen Recording needed.
                    video = nil
                } else {
                    // Step 1: still wanted, still trusted, not paused? Then queue the capture start.
                    let start: Task<HostVideo, Error>? = self.queue.sync {
                        guard self.setupMayContinueLocked(gen, peer: peer), let media = self.media else { return nil }
                        let previous = self.videoStartChain
                        self.videoGeneration = gen
                        let start = Task<HostVideo, Error> {
                            await previous?.value
                            media.setAfterSession(offer.options.afterSession)
                            return try await media.startVideo(quality: offer.options.quality, clientIsPhone: isPhone)
                        }
                        self.videoStartChain = Task { _ = try? await start.value }
                        return start
                    }
                    guard let start else { return }
                    captureStarting = true
                    video = try await start.value
                    captureStarting = false
                    debugLog("host gen=\(gen) capture started")
                }
                // Step 2: re-check before building the peer connection.
                let ready: PeerSession? = self.queue.sync {
                    guard self.setupMayContinueLocked(gen, peer: peer) else { return nil }
                    let ps = PeerSession(role: .host, ice: ice, queue: self.queue, delegate: self)
                    if let video {
                        ps.addVideoTrack(video.track, maxBitrateBps: video.profile.maxBitrateBps, maxFps: video.profile.fps)
                    }
                    self.peerSession = ps
                    self.transfer = self.makeTransferLocked(ps)
                    self.lastInbound = Date()
                    self.heartbeatSeen = false
                    for c in self.pendingRemoteCandidates { ps.addRemoteCandidate(c) }
                    self.pendingRemoteCandidates.removeAll()
                    return ps
                }
                guard let ps = ready else { return }
                let sdp = try await ps.answer(offerSDP: offer.sdp)
                debugLog("host gen=\(gen) answer created")
                // Step 3: and once more before the answer lets the client in.
                self.queue.async {
                    guard self.setupMayContinueLocked(gen, peer: peer) else { return }
                    var a = FHSessionAnswer()
                    a.sdp = sdp
                    if let video { a.display = video.display }
                    self.sendSigned(to: peer.deviceID, .answer(a), session: sid)
                    debugLog("host gen=\(gen) answer sent")
                    // From here on ICE and DTLS get the full connect deadline (F-28).
                    self.armConnectDeadline(gen, seconds: Self.connectTimeout)
                }
            } catch {
                let inCapture = captureStarting
                self.queue.async {
                    self.log.error("offer failed: \(error.localizedDescription, privacy: .public)")
                    guard self.generation == gen else {
                        if self.videoGeneration == gen { self.media?.stopVideo(); self.videoGeneration = nil }
                        return
                    }
                    Telemetry.error(inCapture ? .captureFailed : .other)
                    self.reject(peer.deviceID, session: sid, .unspecified, error.localizedDescription)
                    self.endSessionLocked(reason: .error, notify: false)
                }
            }
        }
    }

    private func handleChannel(_ raw: FHChannelMessage) {
        // One validation step before anything reaches CGEvent (F-15, F-29).
        guard let msg = ChannelValidator.validate(raw) else {
            log.error("dropped invalid channel message")
            return
        }
        // A terminal-only session never drives the pointer, keyboard or clipboard.
        let screenInput = !paused && !sessionOptions.terminalOnly
        switch msg.kind {
        case .pointerMove(let m)?:
            if let last = lastMoveSeq, !Seq.isNewer(m.seq, than: last) { return }
            guard screenInput else { return }
            lastMoveSeq = m.seq
            media?.handle(input: msg, options: sessionOptions)
        case .pointerButton?, .scroll?, .key?, .text?:
            guard screenInput else { return }
            media?.handle(input: msg, options: sessionOptions)
        case .clipboard?:
            guard screenInput else { return }
            // "Share clipboard with devices" off: nothing is put on this Mac's clipboard either.
            guard clipboardAllowedLocked else { return refuseClipboardLocked() }
            media?.handle(input: msg, options: sessionOptions)
        case .unlock(let u)?:
            // Typed only into the lock screen: the provider checks as it types (S4).
            guard screenInput else { return }
            media?.typeUnlock(password: u.password)
        case .terminalOpen(let t)?:
            guard !paused else { return }
            openTerminalLocked(t)
        case .terminalInput(let t)?:
            guard !paused else { return }
            terminal?.write(t.data)
        case .terminalResize(let t)?:
            terminal?.resize(cols: Int(t.cols), rows: Int(t.rows))
        case .releaseAll?:
            media?.handle(input: msg, options: sessionOptions)
        case .ping(let p)?:
            var pong = FHLatencyPong()
            pong.id = p.id
            pong.echoedSentUs = p.sentUs
            var c = FHChannelMessage()
            c.pong = pong
            peerSession?.send(c)
        case .quality(let q)?:
            sessionOptions.quality = q
            if let profile = media?.updateVideo(quality: q, clientIsPhone: clientIsPhone) {
                peerSession?.applyEncoding(maxBitrateBps: profile.maxBitrateBps, maxFps: profile.fps)
            }
        case .selectDisplay(let d)?:
            guard screenInput else { return }
            media?.selectDisplay(d.displayID)
        case .setResolution(let r)?:
            guard screenInput, media?.allowsResolutionChange == true else { return }
            media?.setResolution(r.mode)
        case .setPrivacyScreen(let p)?:
            guard screenInput else { return }
            setPrivacyLocked(p.mode)
        case .setViewport(let v)?:
            // Only changes what is streamed, never the Mac: allowed while paused too.
            guard !sessionOptions.terminalOnly else { return }
            media?.setViewport(v)
        case .fileOffer?, .fileChunk?, .fileEnd?, .fileCancel?:
            // Like the clipboard: never in a terminal-only or paused session.
            guard screenInput, let transfer else { return }
            if case .fileOffer(let o)? = msg.kind, let why = filesBlockedLocked() {
                var c = FHFileCancel(); c.id = o.id; c.reason = why
                var m = FHChannelMessage(); m.fileCancel = c
                peerSession?.sendFile(m)
                return
            }
            transfer.handle(msg)
        case .fileRequest?:
            guard screenInput else { return }
            let now = Date()
            if let last = lastFileRequest, now.timeIntervalSince(last) < Self.fileRequestInterval, now >= last { return }
            lastFileRequest = now
            sendCopiedItemsLocked()
        case .keyframeRequest?:
            // The client lost the picture (e.g. after a network switch): send a keyframe
            // now instead of waiting for libwebrtc's own loss detection.
            KeyframeRequests.request()
        case .end?:
            endSessionLocked(reason: .user, telemetry: .peer)
        default:
            break
        }
    }

    // MARK: - Terminal (queue)

    private func openTerminalLocked(_ req: FHTerminalOpen) {
        guard let ps = peerSession else { return }
        // One terminal per session: a new open replaces the old shell.
        closeTerminalLocked()
        guard let provider = terminals else {
            ps.send(Channel.terminalExit(status: -1, reason: "This Mac's Farhand doesn't support Terminal."))
            return
        }
        if let reason = provider.terminalBlockedReason() {
            ps.send(Channel.terminalExit(status: -1, reason: reason))
            return
        }
        let gen = generation
        // The box lets the event closures find their terminal without retaining it.
        let box = TerminalRef()
        let events = HostTerminalEvents(
            output: { [weak self] data in
                self?.queue.async { self?.terminalOutputLocked(data, from: box, gen: gen) }
            },
            exit: { [weak self] status, reason in
                self?.queue.async { self?.terminalExitedLocked(status: status, reason: reason, from: box, gen: gen) }
            })
        do {
            let t = try provider.openTerminal(cols: Int(req.cols), rows: Int(req.rows), term: req.term, events: events)
            box.terminal = t
            terminal = t
            log.info("terminal opened \(req.cols, privacy: .public)x\(req.rows, privacy: .public)")
            delegateQueue.async { self.delegate?.hostService(self, terminalDidChange: true) }
        } catch {
            log.error("terminal failed to start: \(error.localizedDescription, privacy: .public)")
            Telemetry.error(.terminalFailed)
            ps.send(Channel.terminalExit(status: -1, reason: "Couldn't start the shell: \(error.localizedDescription)"))
        }
    }

    private func terminalOutputLocked(_ data: Data, from box: TerminalRef, gen: UInt64) {
        guard generation == gen, let t = box.terminal, t === terminal, let ps = peerSession else { return }
        ps.send(Channel.terminalOutput(data))
        guard ps.reliableBufferedAmount > Self.terminalHighWater, terminalDrainTimer == nil else { return }
        // The client (or the link) can't keep up: stop reading the PTY until the
        // channel drains, so the shell blocks instead of us buffering without bound.
        t.setReadingPaused(true)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10))
        timer.setEventHandler { [weak self, weak t] in
            guard let self else { return }
            guard let t, t === self.terminal, let ps = self.peerSession else {
                self.terminalDrainTimer?.cancel()
                self.terminalDrainTimer = nil
                return
            }
            guard ps.reliableBufferedAmount < Self.terminalLowWater else { return }
            self.terminalDrainTimer?.cancel()
            self.terminalDrainTimer = nil
            t.setReadingPaused(false)
        }
        terminalDrainTimer = timer
        timer.resume()
    }

    private func terminalExitedLocked(status: Int32, reason: String, from box: TerminalRef, gen: UInt64) {
        guard generation == gen, let t = box.terminal, t === terminal else { return }
        terminal = nil
        terminalDrainTimer?.cancel()
        terminalDrainTimer = nil
        peerSession?.send(Channel.terminalExit(status: status, reason: reason))
        delegateQueue.async { self.delegate?.hostService(self, terminalDidChange: false) }
    }

    /// Hangs up the session's terminal, if any.
    private func closeTerminalLocked() {
        terminalDrainTimer?.cancel()
        terminalDrainTimer = nil
        guard let t = terminal else { return }
        terminal = nil
        t.terminate()
        log.info("terminal closed")
        delegateQueue.async { self.delegate?.hostService(self, terminalDidChange: false) }
    }

    /// Hangs up the current session's terminal, if any, and tells the client why
    /// (e.g. terminal access was just turned off). The session itself stays up.
    public func closeTerminal(reason: String) {
        queue.async {
            guard self.terminal != nil else { return }
            self.closeTerminalLocked()
            self.peerSession?.send(Channel.terminalExit(status: -1, reason: reason))
        }
    }

    /// True while the current session has a terminal open (tests).
    var hasTerminalForTests: Bool { queue.sync { terminal != nil } }

    /// Host -> client message (display changes, cursor, clipboard).
    public func sendToClient(_ msg: FHChannelMessage) {
        queue.async { self.peerSession?.send(msg) }
    }

    private func startStats() {
        statsTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, let ps = self.peerSession else { return }
            if self.sentStatus != nil { self.sendStatusLocked() }
            // While the link is recovering the recovery deadline decides, not liveness.
            if self.heartbeatSeen, self.recoveryStartedAt == nil, Date().timeIntervalSince(self.lastInbound) > Self.livenessTimeout {
                self.log.info("client silent for \(Self.livenessTimeout, privacy: .public) s; ending session")
                self.endSessionLocked(reason: .error, telemetry: .timeout, message: EndMessage.clientSilent)
                return
            }
            Task {
                var s = await ps.stats()
                self.queue.async {
                    // Only the host knows a direct IPv4 path came in through its mapped port.
                    if s.route == .internet, s.localPort > 0, self.mappings[UInt16(clamping: s.localPort)] != nil { s.route = .router }
                    self.lastStats = s
                    if self.peerSession === ps { self.quality?.add(s) }
                }
            }
        }
        t.resume()
        statsTimer = t
    }
}

extension HostService: SignalingTransportDelegate {
    public func transport(_ transport: SignalingTransport, didChange state: SignalingState) {
        delegateQueue.async { self.delegate?.hostService(self, signalingDidChange: state) }
        guard case .connected = state else { return }
        // Back online: finish the revokes the server missed (F-22).
        if !pendingRevokes.isEmpty { Task { await self.retryPendingRevokes() } }
        queue.async {
            // Re-open the pairing window (same token) after a reconnect.
            guard let expiry = self.pairingExpiry, expiry > Date(), let secret = self.inviteSecret else { return }
            self.transport.setPairingWindow(ttlSeconds: UInt32(max(1, expiry.timeIntervalSinceNow.rounded(.up))),
                                            windowToken: PairingInvite.windowToken(for: secret))
        }
    }

    public func transport(_ transport: SignalingTransport, didReceive frame: FHSignalingFrame) {
        queue.async {
            switch frame.kind {
            case .relay(let r)?: self.handleRelay(r)
            case .pairing(let p)?: self.handlePairing(p)
            default: break
            }
        }
    }
}

extension HostService: PeerSessionDelegate {
    public func peer(_ session: PeerSession, didGenerate candidate: FHIceCandidate) {
        guard session === peerSession, let peer = sessionPeer else { return }
        sendSigned(to: peer.deviceID, .ice(candidate))
        advertiseMappingLocked(for: candidate, session: session, peer: peer)
    }

    /// For a local IPv4 UDP host candidate, forwards its port on the router and sends the
    /// client the router's public address as an extra (srflx) candidate. After an ICE
    /// restart the host candidates come again and the mapping is re-advertised.
    private func advertiseMappingLocked(for c: FHIceCandidate, session ps: PeerSession, peer: TrustedPeer) {
        guard !ps.forceRelay, let mapper = portMapper,
              let line = ICECandidateLine(c.candidate), line.isMappableHost else { return }
        let send = { [self] (m: PortMapping) in
            var mc = FHIceCandidate()
            mc.candidate = ICECandidateLine.mapped(from: line, m)
            mc.sdpMid = c.sdpMid
            mc.sdpMlineIndex = c.sdpMlineIndex
            sendSigned(to: peer.deviceID, .ice(mc))
        }
        if let m = mappings[line.port] { send(m); return }
        guard mappingRequested.insert(line.port).inserted else { return }
        let gen = generation
        Task {
            let m = await mapper.map(udpPort: line.port, localIP: line.address)
            self.queue.async {
                guard let m, self.generation == gen, self.peerSession === ps else { return }
                self.mappings[line.port] = m
                self.log.info("advertising router mapping (\(m.method.rawValue, privacy: .public)) for port \(line.port)")
                send(m)
            }
        }
    }

    public func peer(_ session: PeerSession, didChange state: PeerLinkState) {
        guard session === peerSession, let peer = sessionPeer else { return }
        switch state {
        case .connected:
            failTimer?.cancel()
            failTimer = nil
            if recoveryStartedAt != nil {
                // Back after a network change: silence during the outage doesn't count.
                recoveryStartedAt = nil
                lastInbound = Date()
            }
            connectTimer?.cancel()
            connectTimer = nil
            if case .live = sessionPhase {} else { sessionPhase = .live(peer: peer, since: Date()) }
            startStats()
        case .failed, .disconnected:
            // Give the client time to ICE-restart (network switch) before ending. The
            // window starts at the first sign of trouble; disconnected -> failed and
            // later restarts don't restart the clock.
            guard recoveryStartedAt == nil else { break }
            armRecoveryDeadline(session)
        case .closed:
            endSessionLocked(reason: .user, telemetry: .peer)
        default:
            break
        }
    }

    public func peer(_ session: PeerSession, didReceive message: FHChannelMessage) {
        guard session === peerSession else { return }
        // Input is only accepted from a peer that is still trusted (F-05).
        guard let peer = sessionPeer, trust.peer(peer.deviceID) != nil else { return endSessionLocked(reason: .revoked) }
        lastInbound = Date()
        if case .ping? = message.kind { heartbeatSeen = true }
        handleChannel(message)
    }

    public func peer(_ session: PeerSession, didReceiveVideoTrack track: RTCVideoTrack) {}

    public func peerChannelsDidOpen(_ session: PeerSession) {
        guard session === peerSession else { return }
        sentStatus = nil
        sendStatusLocked()
        sendFeaturesLocked()
        updateClipboardWatchLocked()
        if !sessionOptions.terminalOnly, let list = media?.displayList() {
            var m = FHChannelMessage()
            m.displayList = list
            session.send(m)
        }
    }

    /// Sends HostStatus when it differs from what the client last got (always the first
    /// time). `screen_locked` is only reported to screen sessions: a terminal can't type
    /// into the lock screen.
    private func sendStatusLocked() {
        guard let ps = peerSession else { return }
        var status = FHHostStatus()
        status.paused = paused
        status.screenLocked = !sessionOptions.terminalOnly && media?.screenLocked == true
        status.privacyScreen = privacyScreen
        guard status != sentStatus else { return }
        sentStatus = status
        var c = FHChannelMessage()
        c.hostStatus = status
        ps.send(c)
    }

    private func sendFeaturesLocked() {
        guard let ps = peerSession else { return }
        var f = FHHostFeatures()
        f.files = !sessionOptions.terminalOnly && files != nil && filesBlockedLocked() == nil
        f.displaySelect = !sessionOptions.terminalOnly && media?.displayList() != nil
        f.resolution = !sessionOptions.terminalOnly && media?.allowsResolutionChange == true
        f.clipboardSync = clipboardSyncLocked
        f.unlock = !sessionOptions.terminalOnly && media?.canTypeUnlock == true
        f.privacyScreen = !sessionOptions.terminalOnly && privacy?.privacyScreenAllowed == true
        f.viewport = !sessionOptions.terminalOnly && media?.supportsViewport == true
        f.afterSession = !sessionOptions.terminalOnly && media?.supportsAfterSession == true
        f.afterSessionLeave = f.afterSession && media?.allowsLeaveAfterSession == true
        var m = FHChannelMessage()
        m.hostFeatures = f
        ps.send(m)
    }

    /// The owner changed "Allow file transfer": tells the client, and stops transfers
    /// in flight when it was turned off.
    public func filesSettingChanged() {
        queue.async {
            if let why = self.filesBlockedLocked() { self.transfer?.cancelAll(reason: why) }
            self.sendFeaturesLocked()
        }
    }

    /// The owner changed "Share clipboard with devices": starts or stops sending copies and
    /// tells the client.
    public func clipboardSettingChanged() {
        queue.async {
            self.updateClipboardWatchLocked()
            self.sendFeaturesLocked()
        }
    }

    // MARK: - Shared clipboard (queue)

    /// The client asked for it, the owner allows it, and this is a live screen session.
    private var clipboardSyncLocked: Bool {
        sessionOptions.clipboardSync && !sessionOptions.terminalOnly && peerSession != nil
            && clipboard?.sharingAllowed == true
    }

    /// The owner shares this Mac's clipboard with devices (off without a provider).
    private var clipboardAllowedLocked: Bool { clipboard?.sharingAllowed == true }

    /// Tells the client, once a session, why its clipboard didn't arrive (a Mac client
    /// sends its clipboard each time its window becomes key).
    private func refuseClipboardLocked() {
        guard !clipboardRefusalSent else { return }
        clipboardRefusalSent = true
        transfer?.notice(Self.clipboardDisabledReason)
    }

    private func updateClipboardWatchLocked() {
        let want = clipboardSyncLocked
        guard want != clipboardWatching else { return }
        clipboardWatching = want
        guard want else { clipboard?.stopWatching(); return }
        let gen = generation
        clipboard?.startWatching { [weak self] text in
            guard let self else { return }
            self.queue.async {
                // Only to the session it was started for, and never while sharing is paused.
                guard self.generation == gen, self.clipboardSyncLocked, !self.paused, let ps = self.peerSession,
                      !text.isEmpty, ChannelLimits.clipboardFits(text) else { return }
                ps.send(Channel.clipboard(text))
            }
        }
    }

    /// The owner changed "Allow devices to change the resolution": tells the client, and
    /// puts the display back when it was turned off.
    public func resolutionSettingChanged() {
        queue.async {
            if self.media?.allowsResolutionChange == false { self.media?.setResolution(FHDisplayMode()) }
            self.sendFeaturesLocked()
        }
    }

    // MARK: - Privacy screen (queue)

    /// The owner changed "Allow devices to hide this Mac's screen": tells the client, and
    /// takes the cover away when it was turned off.
    /// The owner changed "Let devices leave this Mac unlocked after a session": tells the
    /// client (the choice itself is read when the session ends).
    public func afterSessionSettingChanged() {
        queue.async { self.sendFeaturesLocked() }
    }

    public func privacySettingChanged() {
        queue.async {
            if self.privacy?.privacyScreenAllowed != true, self.privacyScreen != .off || self.privacyAsked {
                self.setPrivacyLocked(.off)
            }
            self.sendFeaturesLocked()
        }
    }

    /// A SetPrivacyScreen from the client in control. The cover names that device; a
    /// host whose owner doesn't allow it stays uncovered (and says so in HostStatus).
    private func setPrivacyLocked(_ requested: FHPrivacyScreen) {
        guard let privacy, let peer = sessionPeer, peerSession != nil else { return }
        let mode: FHPrivacyScreen = privacy.privacyScreenAllowed ? requested : .off
        guard mode != .off || privacyAsked else { return sendStatusLocked() }
        privacyAsked = true
        privacyRequest &+= 1
        let request = privacyRequest
        let gen = generation
        privacy.setPrivacyScreen(mode, deviceName: peer.name) { [weak self] shown in
            guard let self else { return }
            self.queue.async {
                guard self.generation == gen, self.privacyRequest == request else { return }
                self.privacyScreen = shown
                self.sendStatusLocked()
            }
        }
    }

    /// Teardown: the cover goes with the session, whatever was still in flight.
    private func clearPrivacyLocked() {
        privacyRequest &+= 1
        privacyScreen = .off
        guard privacyAsked else { return }
        privacyAsked = false
        privacy?.setPrivacyScreen(.off, deviceName: "") { _ in }
    }

    /// What covers the screen in the current session (tests).
    var privacyScreenForTests: FHPrivacyScreen { queue.sync { privacyScreen } }

    /// The host's answer SDP for the current session (tests).
    var answerSDPForTests: String? { queue.sync { peerSession?.localSDP } }

    // MARK: - Files (queue)

    private func filesBlockedLocked() -> String? {
        guard let files else { return "This Mac's Farhand doesn't support file transfer." }
        return files.filesBlockedReason()
    }

    private func makeTransferLocked(_ ps: PeerSession) -> FileTransfer {
        let t = FileTransfer(space: .host, queue: queue, send: { [weak ps] in ps?.sendFile($0) ?? false },
                             bufferedAmount: { [weak ps] in ps?.filesBufferedAmount ?? 0 },
                             events: { [weak self] event in self?.fileEventLocked(event) })
        t.incomingDirectory = { [weak self] in self?.files?.incomingDirectory() }
        t.refusal = { [weak self] offer in
            guard let self else { return nil }
            if let why = self.filesBlockedLocked() { return why }
            // A clipboard image is the clipboard, whatever channel carries it.
            if offer.purpose == .clipboard, !self.clipboardAllowedLocked { return Self.clipboardDisabledReason }
            return nil
        }
        return t
    }

    private func fileEventLocked(_ event: FileTransferEvent) {
        if case .receivedClipboard(let data, let mime) = event { files?.setClipboard(data: data, mimeType: mime) }
        files?.fileEvent(event)
    }

    /// FileRequest: copied files go as files, a copied image to the client's clipboard,
    /// copied text as Clipboard. An image or text only when the owner shares the clipboard:
    /// "Allow file transfer" alone doesn't hand out what is copied (S1).
    private func sendCopiedItemsLocked() {
        guard let transfer, let ps = peerSession else { return }
        if let why = filesBlockedLocked() { return transfer.notice(why) }
        switch files?.copiedItems() ?? .nothing {
        case .files(let urls):
            let regular = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
            if regular.isEmpty { return transfer.notice("Folders can't be sent yet. Copy the files inside instead.") }
            transfer.send(regular.map { .file($0) })
        case .image(let data, let mime):
            guard clipboardAllowedLocked else { return transfer.notice(Self.clipboardDisabledReason) }
            let ext = mime == "image/png" ? "png" : mime == "image/jpeg" ? "jpg" : "tiff"
            transfer.send([.data(data, name: "Clipboard.\(ext)", mimeType: mime)], purpose: .clipboard)
        case .text(let text):
            guard clipboardAllowedLocked else { return transfer.notice(Self.clipboardDisabledReason) }
            guard ChannelLimits.clipboardFits(text) else { return transfer.notice("The copied text is too long to send (over 240 KB).") }
            ps.send(Channel.clipboard(text))
        case .nothing:
            transfer.notice("Nothing is copied on the Mac. Copy something there first.")
        }
    }
}

/// Lets terminal event closures find their terminal without retaining it.
private final class TerminalRef: @unchecked Sendable {
    weak var terminal: HostTerminal?
}

/// Sliding-window limit on signed offers per peer (security review F-29): at most
/// `maxPerWindow` per `window`, and none closer than `minInterval` to the last one
/// allowed. Only trusted peers reach it, so the map stays small.
struct OfferThrottle {
    var window: TimeInterval = 60
    var maxPerWindow: Int
    var minInterval: TimeInterval
    /// Peers remembered at once, for a throttle that untrusted devices reach: past it,
    /// new peers are refused until others' entries expire.
    var maxPeers: Int?
    private var times: [String: [Date]] = [:]

    init(window: TimeInterval = 60, maxPerWindow: Int, minInterval: TimeInterval, maxPeers: Int? = nil) {
        self.window = window
        self.maxPerWindow = maxPerWindow
        self.minInterval = minInterval
        self.maxPeers = maxPeers
    }

    mutating func allow(_ peer: String, now: Date = Date()) -> Bool {
        if let maxPeers, times[peer] == nil, times.count >= maxPeers {
            times = times.filter { $0.value.contains { now.timeIntervalSince($0) < window } }
            guard times.count < maxPeers else { return false }
        }
        var recent = (times[peer] ?? []).filter { now.timeIntervalSince($0) < window }
        defer { times[peer] = recent }
        if let last = recent.last, now.timeIntervalSince(last) < minInterval { return false }
        guard recent.count < maxPerWindow else { return false }
        recent.append(now)
        return true
    }
}

/// Why the host ended a session with `.error`, sent in `SessionEnd.message` so the client
/// can say more than "Session ended by an error" (README §6, SessionEnd).
public enum EndMessage {
    public static let setupTimeout = "The connection to the Mac couldn't be set up in time."
    public static var linkLost: String {
        "The connection to the Mac was lost and didn't come back within \(Int(HostService.recoveryTimeout)) seconds."
    }
    public static let clientSilent = "The Mac stopped hearing from this device."

    /// Longest message a client shows (anything longer is cut).
    public static let maxLength = 240

    /// What a client shows for a received message: one line, printable, bounded.
    public static func sanitized(_ s: String) -> String {
        let line = String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line.count > maxLength ? String(line.prefix(maxLength - 1)) + "…" : line
    }
}
