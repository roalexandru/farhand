import AppKit
import Combine
import FarhandClient
import FarhandCore
import FarhandHost
import Foundation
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
    @Published var paused = UserDefaults.standard.bool(forKey: "host.paused") {
        didSet {
            UserDefaults.standard.set(paused, forKey: "host.paused")
            service.paused = paused
            if paused { endSession(.hostPaused) }
        }
    }

    let identity: DeviceIdentity
    let trust = TrustStore.clients()
    let api: APIClient
    let service: HostService
    let media: ScreenCaptureMedia
    private var hotkey: GlobalHotkey?
    private let sleep = SleepAssertion()
    private var overlay: ControlledOverlay?
    private var permTimer: Timer?
    private var statsTimer: Timer?
    private var trustObserver: NSObjectProtocol?
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "host-app")

    var isLive: Bool { if case .live = session { true } else { false } }
    var controllingPeer: TrustedPeer? {
        switch session {
        case .live(let p, _), .connecting(let p): p
        case .idle: nil
        }
    }

    init(identity: DeviceIdentity, api: APIClient) {
        self.identity = identity
        self.api = api
        let transport = SignalingClient(hostID: identity.deviceID, api: api)
        service = HostService(identity: identity, trust: trust, transport: transport, api: api,
                              hostName: Host.current().localizedName ?? "Mac") {
            try await api.iceConfig()
        }
        media = ScreenCaptureMedia()
        super.init()
        service.media = media
        service.delegate = self
        service.paused = paused
        media.isPaused = { [weak self] in self?.service.paused ?? false }
        media.sendToClient = { [weak service] m in service?.sendToClient(m) }
        media.onError = { [weak self] msg in
            DispatchQueue.main.async { self?.lastError = msg; self?.endSession(.error) }
        }
        clients = trust.all
        trustObserver = NotificationCenter.default.addObserver(forName: TrustStore.didChange, object: trust, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.clients = self?.trust.all ?? [] }
        }
    }

    func start() {
        service.start()
        hotkey = GlobalHotkey { [weak self] in
            // Synchronous: the stream is stopped before this returns (< 1 s).
            MainActor.assumeIsolated { self?.endSession(.hotkey, now: true) }
        }
        permTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
    }

    func refreshPermissions() {
        let p = Permissions.snapshot()
        if p != permissions { permissions = p }
    }

    // MARK: actions

    func endSession(_ reason: FHEndReason = .user, now: Bool = false) {
        if now { service.endSessionNow(reason: reason) } else { service.endSession(reason: reason) }
        media.releaseAllInput()
    }

    func openPairing() { service.openPairing() }
    func closePairing() { service.closePairing() }
    func approvePairing() { service.approvePairing() }
    func rejectPairing() { service.rejectPairing() }

    func revoke(_ peer: TrustedPeer) {
        Task {
            do { try await service.revoke(peer.deviceID) } catch {
                lastError = "Removed locally; the server didn't confirm: \(error.localizedDescription)"
            }
        }
    }

    // MARK: live state side-effects

    private func applySession(_ phase: HostSessionPhase) {
        session = phase
        switch phase {
        case .live(let peer, _):
            sleep.begin()
            if overlay == nil { overlay = ControlledOverlay() }
            overlay?.show(deviceName: peer.name)
            statsTimer?.invalidate()
            statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { if let s = self?.service.lastStats { self?.stats = s } }
            }
        case .connecting:
            break
        case .idle:
            sleep.end()
            overlay?.hide()
            statsTimer?.invalidate()
            statsTimer = nil
            stats = SessionStats()
        }
    }
}

extension HostController: HostServiceDelegate {
    nonisolated func hostService(_ service: HostService, sessionDidChange phase: HostSessionPhase) {
        MainActor.assumeIsolated { applySession(phase) }
    }

    nonisolated func hostService(_ service: HostService, pairingDidChange phase: HostPairingPhase) {
        MainActor.assumeIsolated { pairing = phase }
    }

    nonisolated func hostService(_ service: HostService, signalingDidChange state: SignalingState) {
        MainActor.assumeIsolated { signaling = state }
    }

    nonisolated func hostService(_ service: HostService, rejected error: PeerMessageError, from deviceID: String) {
        MainActor.assumeIsolated { log.warning("rejected message from \(deviceID, privacy: .public): \(String(describing: error), privacy: .public)") }
    }
}
