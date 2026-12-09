import AppKit
import Combine
import FarhandClient
import FarhandCore
import FarhandHost
import Foundation
import IOKit.pwr_mgt
import LocalAuthentication
import os

/// The Mac host: owns HostService + capture/injection, the hotkey, sleep
/// assertion, permissions polling and the "being controlled" overlay.
@MainActor
final class HostController: NSObject, ObservableObject {
    @Published private(set) var session: HostSessionPhase = .idle
    @Published private(set) var pairing: HostPairingPhase = .closed
    @Published private(set) var signaling: SignalingState = .idle
    @Published private(set) var permissions = Permissions.snapshot()
    @Published private(set) var clients: [TrustedPeer] = []
    @Published private(set) var stats = SessionStats()
    @Published private(set) var lastError: String?
    /// Persisted in the HMAC-authenticated trust store, not UserDefaults, so other
    /// processes can't silently un-pause hosting (security review F-01). Starts
    /// paused; `init` loads the stored value.
    @Published var paused = true {
        didSet {
            if !trust.setFlag(Self.pausedFlag, paused) { lastError = "Couldn't save the pause setting." }
            service.paused = paused
            if paused { endSession(.hostPaused) } else { setPausedByHotkey(false) }
            updateKeepAwake()
        }
    }
    /// Keep the Mac out of idle system sleep while hosting, so paired devices can reach it.
    /// A sleeping Mac drops its connection to the relay and can't be woken over it.
    @Published var keepAwake = UserDefaults.standard.object(forKey: HostController.keepAwakeKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: Self.keepAwakeKey)
            updateKeepAwake()
        }
    }
    // The four switches below are kept, like Pause and terminal access, in the
    // HMAC-authenticated trust store (`HostSetting`), not UserDefaults: another process
    // could write a default and open the gate while Settings still showed it off (F-01,
    // S7). `init` loads them; the gates read the store, never these published copies.

    /// "Use router port mapping" (Settings). During a session the Mac asks the home router
    /// (PCP, NAT-PMP or UPnP) to forward the session's UDP port, so a device on another
    /// network can connect directly instead of through the relay. The mapping is removed
    /// when the session ends.
    @Published var allowRouterMapping = true {
        didSet {
            guard allowRouterMapping != oldValue else { return }
            if !loadingSettings { save(.routerMapping, allowRouterMapping) }
            service.portMapper = allowRouterMapping ? portMapper : nil
        }
    }
    private let portMapper = RouterPortMapper()
    /// "Allow file transfer" (Settings): paired devices can send files to Downloads and
    /// fetch the files copied on this Mac. Turning it off stops transfers in flight.
    @Published var allowFileTransfer = true {
        didSet {
            guard allowFileTransfer != oldValue else { return }
            if !loadingSettings { save(.fileTransfer, allowFileTransfer) }
            service.filesSettingChanged()
        }
    }
    let hostFiles = HostFiles()
    /// "Share clipboard with devices" (Settings): text copied on this Mac goes to the
    /// device controlling it (when that device asks), and that device may set or fetch
    /// this Mac's clipboard. Turning it off stops all of it at once.
    @Published var shareClipboard = true {
        didSet {
            guard shareClipboard != oldValue else { return }
            if !loadingSettings { save(.clipboard, shareClipboard) }
            service.clipboardSettingChanged()
        }
    }
    let hostClipboard = HostClipboard()
    /// "Allow devices to change the resolution" (Settings): a client may run the shown
    /// display at another resolution during its session. Turning it off puts it back.
    @Published var allowResolutionChange = true {
        didSet {
            guard allowResolutionChange != oldValue else { return }
            if !loadingSettings { save(.resolutionChange, allowResolutionChange) }
            service.resolutionSettingChanged()
        }
    }

    /// "Allow devices to hide this Mac's screen" (Settings): the device in control may cover
    /// this Mac's screen (the privacy screen). Turning it off uncovers it at once.
    @Published var allowPrivacyScreen = true {
        didSet {
            guard allowPrivacyScreen != oldValue else { return }
            if !loadingSettings { save(.privacyScreen, allowPrivacyScreen) }
            service.privacySettingChanged()
        }
    }
    /// "Block this Mac's keyboard and mouse while its screen is hidden" (Settings, off by
    /// default). Never without a working emergency shortcut.
    @Published var privacyInputLock = false {
        didSet {
            guard privacyInputLock != oldValue else { return }
            if !loadingSettings { save(.privacyInputLock, privacyInputLock) }
            updateInputLock()
        }
    }
    /// "Let devices leave this Mac unlocked after a session" (Settings, on by default). The
    /// device in control chooses what happens when its session ends; off, its "leave it as
    /// it is" puts this Mac back as the session found it instead.
    @Published var leaveAfterSession = true {
        didSet {
            guard leaveAfterSession != oldValue, !loadingSettings else { return }
            save(.leaveAfterSession, leaveAfterSession)
            service.afterSessionSettingChanged()
        }
    }
    /// The privacy screen's cover over this Mac's displays.
    let privacyCover = PrivacyCover()
    /// What the cover shows now (`.off` when nothing covers the screen).
    @Published private(set) var privacyScreen: FHPrivacyScreen = .off
    /// Bumped by every privacy-screen request: an older one still waiting is dropped.
    private var privacyRequest = 0
    /// The input lock holds the local-input tap.
    private var inputLockHeld = false
    /// The cover went up before the session's history entry existed: noted when it does.
    fileprivate var privacyNotePending = false

    /// "Notify when a device connects" (Settings): a notification when a session starts
    /// (F-10). Asks for notification permission when switched on.
    @Published var notifyOnConnect = true {
        didSet {
            guard notifyOnConnect != oldValue, !loadingSettings else { return }
            save(.sessionNotifications, notifyOnConnect)
            if notifyOnConnect { SessionNotifier.requestPermission() }
        }
    }
    /// Who connected and when (F-10), newest first; shown in Settings ▸ Devices.
    @Published private(set) var recentSessions: [HostSessionRecord] = []
    private let history = HostSessionHistory()
    /// The history entry of the live session.
    private(set) var liveSessionRecord: String?

    private func save(_ setting: HostSetting, _ on: Bool) {
        if !setting.set(on, in: trust) { lastError = "Couldn't save the setting. It holds until Farhand quits and is saved once your keychain is unlocked." }
    }

    /// Set while `loadHostSettings` copies stored values in: they aren't saved back.
    private var loadingSettings = false

    /// Reads the four switches from the trust store (at launch, and when it unlocks).
    private func loadHostSettings() {
        loadingSettings = true
        defer { loadingSettings = false }
        allowRouterMapping = HostSetting.routerMapping.isOn(trust)
        allowFileTransfer = HostSetting.fileTransfer.isOn(trust)
        shareClipboard = HostSetting.clipboard.isOn(trust)
        allowResolutionChange = HostSetting.resolutionChange.isOn(trust)
        notifyOnConnect = HostSetting.sessionNotifications.isOn(trust)
        allowPrivacyScreen = HostSetting.privacyScreen.isOn(trust)
        privacyInputLock = HostSetting.privacyInputLock.isOn(trust)
        leaveAfterSession = HostSetting.leaveAfterSession.isOn(trust)
    }
    /// "Allow terminal access" (Settings). Stored, like Pause, in the HMAC-authenticated
    /// trust store rather than UserDefaults, so another process can't quietly turn shell
    /// access back on (F-01). Turning it off hangs up a running terminal.
    @Published var allowTerminal = true {
        didSet {
            guard allowTerminal != oldValue else { return }
            if !trust.setFlag(Self.terminalDisabledFlag, !allowTerminal) { lastError = "Couldn't save the terminal setting." }
            if !allowTerminal { service.closeTerminal(reason: TerminalDefaults.disabledReason) }
        }
    }
    /// A terminal is open in the current session (the overlay and menu say so).
    @Published private(set) var terminalActive = false
    /// The session pill was clicked away for the current session (the menu bar item
    /// still shows the session). Reset by anything that changes what's going on.
    @Published private(set) var bannerHidden = false
    /// The session the pill was hidden for ("deviceID|start"), so a new session or
    /// another device always shows it again.
    private var bannerHiddenFor: String?
    /// The pause came from the emergency hotkey (shown in the menu until resumed).
    @Published private(set) var pausedByHotkey = false
    /// Why the emergency hotkey couldn't be registered; nil when it works.
    @Published private(set) var hotkeyProblem: String?

    let identity: DeviceIdentity
    let trust = TrustStore.clients()
    let api: APIClient
    let service: HostService
    let media: ScreenCaptureMedia
    let terminalHost: TerminalHost
    private var hotkey: GlobalHotkey?
    private let sleep = SleepAssertion()
    private let systemAwake = SleepAssertion(type: kIOPMAssertionTypePreventUserIdleSystemSleep)
    private var wakeObserver: NSObjectProtocol?
    private var overlay: ControlledOverlay?
    private var permTimer: Timer?
    private var statsTimer: Timer?
    private var trustObserver: NSObjectProtocol?
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "host-app")
    private static let pausedFlag = "host.paused"
    private static let pausedByHotkeyFlag = "host.pausedByHotkey"
    static let keepAwakeKey = "host.keepAwake"
    static let terminalDisabledFlag = "host.terminalDisabled"

    var isLive: Bool { if case .live = session { true } else { false } }
    var controllingPeer: TrustedPeer? {
        switch session {
        case .live(let p, _), .connecting(let p): p
        case .idle: nil
        }
    }

    #if DEBUG
    /// Debug builds only: pairing and session states for screenshots (`-FarhandDemoPairing`,
    /// `-FarhandDemoSession`). Nothing reaches the network.
    func showDemo(pairing p: HostPairingPhase? = nil, session s: HostSessionPhase? = nil, clients c: [TrustedPeer]? = nil,
                  sessions: [HostSessionRecord]? = nil) {
        if let c { clients = c }
        if let sessions { recentSessions = sessions }
        if let p { pairing = p }
        if let s { session = s }
    }

    /// Debug builds only (`-FarhandDemoStatus <name>`): the menu bar item and menu in one
    /// host state, for screenshots. The host isn't started, so nothing changes it after.
    func showDemoStatus(_ name: String, peer: TrustedPeer) {
        switch name {
        case "setup": permissions = PermissionsSnapshot(screenRecording: false, accessibility: false, launchAtLogin: false)
        case "connecting": signaling = .connecting
        case "reconnecting": signaling = .reconnecting(attempt: 2)
        case "rejected": signaling = .rejected("This Mac isn't registered. Pair it again.")
        case "offline": signaling = .closed
        case "emergency": signaling = .connected(role: .host); paused = true; pausedByHotkey = true
        case "hotkey": signaling = .connected(role: .host); hotkeyProblem = "another app uses it"
        case "incoming": signaling = .connected(role: .host); session = .connecting(peer: peer)
        case "terminal", "live", "relay":
            signaling = .connected(role: .host)
            session = .live(peer: peer, since: Date())
            terminalActive = name == "terminal"
            var st = SessionStats()
            if name != "terminal" { st.width = 1920; st.height = 1080; st.fps = 60 }
            st.route = name == "relay" ? .relay : .lan
            stats = st
        default: signaling = .connected(role: .host)
        }
    }
    #endif

    init(identity: DeviceIdentity, api: APIClient) {
        self.identity = identity
        self.api = api
        let transport = SignalingClient(hostID: identity.deviceID, api: api)
        service = HostService(identity: identity, trust: trust, transport: transport, api: api,
                              hostName: Host.current().localizedName ?? "Mac") {
            try await api.iceConfig()
        }
        media = ScreenCaptureMedia()
        terminalHost = TerminalHost()
        super.init()
        // Fail closed and visibly: if the trust file didn't verify, nobody is trusted
        // and hosting stays paused until the owner turns Pause off. (Observers don't
        // run for assignments in init.)
        let legacyPaused = UserDefaults.standard.bool(forKey: Self.pausedFlag)  // pre-F-01 builds
        paused = trust.flag(Self.pausedFlag) || legacyPaused || trust.problem != nil
        pausedByHotkey = trust.flag(Self.pausedByHotkeyFlag)
        if let problem = trust.problem { lastError = problem.message }
        if legacyPaused {
            // Only drop the old default once the authenticated store holds the pause.
            if trust.setFlag(Self.pausedFlag, true) { UserDefaults.standard.removeObject(forKey: Self.pausedFlag) }
        }
        UserDefaults.standard.removeObject(forKey: Self.pausedByHotkeyFlag)
        if let problem = trust.problem { log.error("trusted-clients store not loaded: \(String(describing: problem), privacy: .public)") }
        service.media = media
        // Read on the session queue at every TerminalOpen; the trust store is thread-safe.
        terminalHost.isAllowed = { [trust] in !trust.flag(Self.terminalDisabledFlag) }
        allowTerminal = !trust.flag(Self.terminalDisabledFlag)
        service.terminals = terminalHost
        #if !DEBUG
        // Installs up to 0.1.10 kept these in UserDefaults: take the owner's choices over,
        // once. (Not in Debug builds, whose defaults the end-to-end suite switches at run
        // time: see HostSetting.isOn.)
        HostSetting.migrate(into: trust)
        #endif
        loadHostSettings()
        // The gates read the protected store each time, on the session queue.
        hostFiles.isAllowed = { [trust] in HostSetting.fileTransfer.isOn(trust) }
        hostClipboard.isAllowed = { [trust] in HostSetting.clipboard.isOn(trust) }
        service.files = hostFiles
        service.clipboard = hostClipboard
        service.privacy = self
        media.afterSessionEnabled = { true }
        media.allowLeaveAfterSession = { [trust] in HostSetting.leaveAfterSession.isOn(trust) }
        #if !DEBUG
        // Approving a pairing while a device is in control needs the person at this Mac:
        // Touch ID or the account password, which injected clicks can't give (S2). Debug
        // builds skip it: the end-to-end suite approves pairings with nobody there.
        service.confirmOwner = { done in
            let context = LAContext()
            context.evaluatePolicy(.deviceOwnerAuthentication,
                                   localizedReason: "pair a new device while this Mac is being controlled") { ok, _ in
                withExtendedLifetime(context) { done(ok) }
            }
        }
        #endif
        hostFiles.onEvent = { event in
            switch event {
            case .receivedFile(_, _, let index, let count) where index == count - 1: Telemetry.feature(.filesReceived)
            case .sent(_, let index, let count) where index == count - 1: Telemetry.feature(.filesSent)
            default: break
            }
        }
        service.portMapper = allowRouterMapping ? portMapper : nil
        service.delegate = self
        service.paused = paused
        media.isPaused = { [weak self] in self?.service.paused ?? false }
        media.allowResolution = { [trust] in HostSetting.resolutionChange.isOn(trust) }
        media.sendToClient = { [weak service] m in service?.sendToClient(m) }
        media.onError = { [weak self] msg in
            Telemetry.error(.captureFailed)
            DispatchQueue.main.async { self?.lastError = msg; self?.endSession(.error, message: msg) }
        }
        clients = trust.all
        recentSessions = history.sessions
        trustObserver = NotificationCenter.default.addObserver(forName: TrustStore.didChange, object: trust, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.clients = self?.trust.all ?? [] }
        }
    }

    func start() {
        service.start()
        updateKeepAwake()
        // After a sleep the relay socket is dead; reconnect at once instead of waiting for backoff.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.service.reconnectSignaling() }
        }
        let hk = GlobalHotkey { [weak self] in
            MainActor.assumeIsolated { self?.emergencyStop() }
        }
        hotkey = hk
        // Surface a failed registration instead of advertising a shortcut that does nothing (F-11).
        hotkeyProblem = hk.failureDescription
        if let problem = hotkeyProblem { log.error("emergency hotkey unavailable: \(problem, privacy: .public)") }
        permTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPermissions()
                self?.retryTrustStore()   // cheap no-op unless the store is waiting for its key
            }
        }
    }

    func refreshPermissions() {
        let p = Permissions.snapshot()
        if p != permissions { permissions = p }
    }

    // MARK: actions

    /// The panic hotkey is a lockout, not just an End (security review F-11): new
    /// offers are refused from this moment on, the session (live or connecting)
    /// stops synchronously, and hosting stays paused until the owner turns
    /// Pause off in the menu.
    func emergencyStop() {
        service.paused = true                 // refuse offers before anything else
        removePrivacyCover()                  // the Mac's own keyboard and screen back at once
        endSession(.hotkey, now: true)        // stream stopped before this returns (< 1 s)
        setPausedByHotkey(true)
        if !paused { paused = true }          // persist; its own end is a no-op by now
    }

    private func setPausedByHotkey(_ on: Bool) {
        guard pausedByHotkey != on else { return }
        pausedByHotkey = on
        // Kept in memory and retried when the store can write again; say so meanwhile.
        if !trust.setFlag(Self.pausedByHotkeyFlag, on) { lastError = Self.unsavedPauseMessage }
    }

    static let unsavedPauseMessage = "Couldn't save the pause setting. It holds until Farhand quits and is saved once your keychain is unlocked."

    /// The trusted-clients store couldn't be unlocked at launch (e.g. locked keychain):
    /// retry it, and once it recovers restore the saved pause state (F-01 follow-up;
    /// previously only an app restart recovered). Unsaved changes made meanwhile (a
    /// revoke, a pause) are re-applied by the store itself.
    private func retryTrustStore() {
        guard trust.reloadIfKeyUnavailable() else { return }
        log.notice("trusted-clients store unlocked")
        lastError = nil
        let storedPause = trust.flag(Self.pausedFlag)
        pausedByHotkey = trust.flag(Self.pausedByHotkeyFlag)
        if paused != storedPause { paused = storedPause }
        #if !DEBUG
        HostSetting.migrate(into: trust)
        #endif
        loadHostSettings()
        allowTerminal = !trust.flag(Self.terminalDisabledFlag)
        clients = trust.all
    }

    /// One-time explanation shown in the menu (e.g. the device identity was replaced).
    func showNotice(_ message: String) { lastError = message }

    /// `now` skips the polite goodbye (emergency shortcut, quit), so it carries no message.
    func endSession(_ reason: FHEndReason = .user, now: Bool = false, message: String = "") {
        assert(!now || message.isEmpty, "endSessionNow sends no message")
        if now { service.endSessionNow(reason: reason) } else { service.endSession(reason: reason, message: message) }
        media.releaseAllInput()
    }

    /// The pairing window is on screen (between its `openPairing` and `closePairing`).
    private var pairingWindowOpen = false

    /// Shows a new code in the pairing window. The service refuses while a device is in
    /// control (S2). Should a stream be running all the same, the window is taken out of
    /// it before the code appears, not at the capture's next one-second check.
    func openPairing() {
        pairingWindowOpen = true
        guard media.hasStream else { return service.openPairing() }
        Task { @MainActor in
            if await !media.excludePrivateWindows(expecting: "Pair a Device") { log.error("pairing window not excluded from the stream") }
            // The window may have closed meanwhile: its closePairing must stay the last word.
            if pairingWindowOpen { service.openPairing() }
        }
    }

    func closePairing() {
        pairingWindowOpen = false
        service.closePairing()
    }
    func approvePairing(code: String) { service.approvePairing(code: code) }
    func rejectPairing() { service.rejectPairing() }

    func revoke(_ peer: TrustedPeer) {
        Task {
            do { try await service.revoke(peer.deviceID) } catch HostServiceError.revokeNotSaved {
                lastError = HostServiceError.revokeNotSaved.localizedDescription
            } catch {
                // Remembered and retried when the connection is back (F-22).
                lastError = "Removed from this Mac. Farhand couldn't reach its service (\(error.localizedDescription)); it will finish removing the device there when it's back online."
            }
        }
    }

    /// "Copy link": rotates the invite first, so the copied link is the only valid one
    /// and expires with the fresh window (security review F-04).
    func copyInviteLink(_ copy: @escaping @MainActor (PairingInvite) -> Void) {
        service.rotateInvite { invite in
            DispatchQueue.main.async { MainActor.assumeIsolated { copy(invite) } }
        }
    }

    private func updateKeepAwake() {
        if keepAwake && !paused { systemAwake.begin(reason: "Farhand: reachable for remote control") } else { systemAwake.end() }
    }

    // MARK: live state side-effects

    private func applySession(_ phase: HostSessionPhase) {
        session = phase
        switch phase {
        case .live(let peer, let since):
            noteSessionStarted(peer, at: since)
            sleep.begin()
            showOverlay(peer)
            statsTimer?.invalidate()
            statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { if let s = self?.service.lastStats { self?.stats = s } }
            }
        case .connecting:
            noteSessionEnded()
        case .idle:
            noteSessionEnded()
            sleep.end()
            terminalActive = false
            bannerHiddenFor = nil
            bannerHidden = false
            overlay?.hide()
            removePrivacyCover()
            statsTimer?.invalidate()
            statsTimer = nil
            stats = SessionStats()
        }
    }
}

extension HostController {
    /// A session went live: put it in the history and tell the owner (F-10). The
    /// notification setting is read from the protected store, not the published copy.
    fileprivate func noteSessionStarted(_ peer: TrustedPeer, at start: Date) {
        guard liveSessionRecord == nil else { return }
        let terminal = service.sessionIsTerminalOnly
        liveSessionRecord = history.begin(deviceID: peer.deviceID, deviceName: peer.name, kind: terminal ? .terminal : .screen, at: start)
        if privacyNotePending, let id = liveSessionRecord { history.notePrivacyScreen(id) }
        privacyNotePending = false
        recentSessions = history.sessions
        if HostSetting.sessionNotifications.isOn(trust) { SessionNotifier.sessionStarted(deviceName: peer.name, terminal: terminal) }
    }

    /// Call before `stats` is reset: the route is the last one the session used.
    fileprivate func noteSessionEnded() {
        if case .idle = session { privacyNotePending = false }
        guard let id = liveSessionRecord else { return }
        liveSessionRecord = nil
        history.end(id, route: stats.route)
        recentSessions = history.sessions
    }

    /// When `peer` last connected, if the history still has it.
    func lastConnected(_ peer: TrustedPeer) -> Date? {
        recentSessions.first { $0.deviceID == peer.deviceID }?.start
    }

    /// The amber "being controlled" pill, also for terminal sessions. Stays tucked in the
    /// menu bar if the person hid it for this same session.
    fileprivate func showOverlay(_ peer: TrustedPeer) {
        if overlay == nil {
            let o = ControlledOverlay()
            o.onClick = { [weak self] in self?.hideBanner() }
            overlay = o
        }
        let key = sessionKey
        if bannerHiddenFor != nil && bannerHiddenFor != key { bannerHiddenFor = nil }
        bannerHidden = bannerHiddenFor != nil
        overlay?.show(deviceName: peer.name, terminal: terminalActive, hotkeyAvailable: hotkeyProblem == nil,
                      visible: !bannerHidden)
    }

    fileprivate func applyTerminal(_ active: Bool) {
        // A shell opening is more access than before: show the pill again.
        if active && !terminalActive { bannerHiddenFor = nil }
        terminalActive = active
        if case .live(let peer, _) = session { showOverlay(peer) }
    }

    /// Identifies the live session; nil when there isn't one.
    private var sessionKey: String? {
        if case .live(let peer, let since) = session { return "\(peer.deviceID)|\(since.timeIntervalSince1970)" }
        return nil
    }

    /// The pill was clicked: tuck it into the menu bar for the rest of this session.
    func hideBanner() {
        guard let key = sessionKey else { return }
        bannerHiddenFor = key
        bannerHidden = true
        overlay?.collapse()
    }

    /// "Show Session Banner" in the menu.
    func showBanner() {
        bannerHiddenFor = nil
        if case .live(let peer, _) = session { showOverlay(peer) }
    }
}

// MARK: - Privacy screen

extension HostController: HostPrivacyProvider {
    /// Read on the session queue; the trust store is thread-safe.
    nonisolated var privacyScreenAllowed: Bool { HostSetting.privacyScreen.isOn(trust) }

    nonisolated func setPrivacyScreen(_ mode: FHPrivacyScreen, deviceName: String, done: @escaping @Sendable (FHPrivacyScreen) -> Void) {
        Task { @MainActor in await self.applyPrivacyScreen(mode, deviceName: deviceName, done: done) }
    }

    /// Shows the cover, and reports it only once it is out of the stream; otherwise the
    /// device would see the cover instead of the screen, so it is taken away again.
    private func applyPrivacyScreen(_ mode: FHPrivacyScreen, deviceName: String, done: @escaping @Sendable (FHPrivacyScreen) -> Void) async {
        privacyRequest += 1
        let request = privacyRequest
        let style: PrivacyCover.Style
        switch mode {
        case .frosted: style = .frosted
        case .opaque: style = .opaque
        default:
            removePrivacyCover()
            return done(.off)
        }
        guard HostSetting.privacyScreen.isOn(trust), isLive || controllingPeer != nil else {
            removePrivacyCover()
            return done(.off)
        }
        let hotkey = hotkeyProblem == nil
        privacyCover.show(style, deviceName: deviceName,
                          stopHint: hotkey ? "Press \(GlobalHotkey.displayString) to end the session." : "To end the session, use Farhand in the menu bar.",
                          coversMenuBar: hotkey)
        let excluded = media.hasStream ? await media.excludePrivateWindows(expecting: PrivacyScreenWindow.title) : true
        guard request == privacyRequest else { return }      // a newer request answers for itself
        guard excluded else {
            log.error("privacy screen not excluded from the stream; removed")
            removePrivacyCover()
            return done(.off)
        }
        privacyScreen = mode
        updateInputLock()
        if let id = liveSessionRecord { history.notePrivacyScreen(id); recentSessions = history.sessions } else { privacyNotePending = true }
        Telemetry.feature(.privacyScreen)
        done(mode)
    }

    /// Takes the cover and the input lock away (session end, emergency stop, setting off).
    func removePrivacyCover() {
        privacyRequest += 1
        privacyCover.hide()
        privacyScreen = .off
        updateInputLock()
    }

    /// The input lock holds while the cover shows, the owner wants it, and the emergency
    /// shortcut works (the one way back for the person at the Mac).
    private func updateInputLock() {
        let want = privacyScreen != .off && privacyInputLock && HostSetting.privacyInputLock.isOn(trust) && hotkeyProblem == nil
        if want && !inputLockHeld {
            media.localInput.acquire()
            inputLockHeld = true
        }
        media.localInput.blocking = want
        if !want && inputLockHeld {
            media.localInput.release()
            inputLockHeld = false
        }
    }

    #if DEBUG
    /// Debug builds only (`-FarhandDemoPrivacy frosted|opaque`): the cover for screenshots.
    func showDemoPrivacy(_ name: String) {
        privacyCover.show(name == "opaque" ? .opaque : .frosted, deviceName: "Alex's iPhone",
                          stopHint: "Press \(GlobalHotkey.displayString) to end the session.", coversMenuBar: true)
    }
    #endif
}

extension HostController: HostServiceDelegate {
    nonisolated func hostService(_ service: HostService, sessionDidChange phase: HostSessionPhase) {
        MainActor.assumeIsolated { applySession(phase) }
    }

    nonisolated func hostService(_ service: HostService, pairingDidChange phase: HostPairingPhase) {
        MainActor.assumeIsolated {
            pairing = phase
            switch phase {
            case .showingCode: Telemetry.onboarding(.pairingCodeShown)
            case .finished: Telemetry.onboarding(.paired)
            case .failed: Telemetry.error(.pairingFailed)
            default: break
            }
        }
    }

    nonisolated func hostService(_ service: HostService, signalingDidChange state: SignalingState) {
        MainActor.assumeIsolated { signaling = state }
    }

    nonisolated func hostService(_ service: HostService, terminalDidChange active: Bool) {
        MainActor.assumeIsolated { applyTerminal(active) }
    }

    nonisolated func hostService(_ service: HostService, rejected error: PeerMessageError, from deviceID: String) {
        MainActor.assumeIsolated { log.warning("rejected message from \(deviceID, privacy: .public): \(String(describing: error), privacy: .public)") }
    }
}
