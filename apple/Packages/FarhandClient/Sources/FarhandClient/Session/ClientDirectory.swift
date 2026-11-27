import FarhandCore
import Foundation

/// Client-side state shared by the iPhone app and the Mac client: paired
/// Macs, their online status, pairing via invite, and session creation.
@MainActor
public final class ClientDirectory: NSObject, ObservableObject {
    public struct HostRow: Identifiable, Equatable {
        public var peer: TrustedPeer
        public var online: Bool?
        public var lastSeen: Date?
        public var id: String { peer.deviceID }
    }

    @Published public private(set) var hosts: [HostRow] = []
    @Published public private(set) var pairing: ClientPairingPhase = .idle
    @Published public private(set) var refreshError: String?

    public let identity: DeviceIdentity
    public let trust: TrustStore
    public let deviceName: String
    private var apis: [String: APIClient] = [:]
    private var activePairing: ClientPairing?
    private var online: [String: (Bool, Date?)] = [:]
    private var observer: NSObjectProtocol?

    public init(identity: DeviceIdentity, trust: TrustStore = .hosts(), deviceName: String) {
        self.identity = identity
        self.trust = trust
        self.deviceName = deviceName
        super.init()
        rebuild()
        observer = NotificationCenter.default.addObserver(forName: TrustStore.didChange, object: trust, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    /// One API client per server (hosts paired through a dev server carry their own base).
    public func api(for apiBase: String = "") -> APIClient {
        let base = APIClient.base(from: Self.allowedAPIBase(apiBase))
        if let a = apis[base.absoluteString] { return a }
        let name = deviceName
        let a = APIClient(baseURL: base, identity: identity, deviceName: { name })
        apis[base.absoluteString] = a
        return a
    }

    /// Release builds only talk to the official server; a QR can't redirect them.
    /// Debug builds accept any base so local `wrangler dev` works.
    nonisolated static func allowedAPIBase(_ apiBase: String) -> String {
        #if DEBUG
        return apiBase
        #else
        guard let u = URL(string: apiBase), u.scheme == "https", u.host == APIClient.defaultBase.host else { return "" }
        return apiBase
        #endif
    }

    private func rebuild() {
        hosts = trust.all.map { p in
            let o = online[p.deviceID]
            return HostRow(peer: p, online: o?.0, lastSeen: o?.1)
        }
    }

    /// Refresh online status from the Worker (and drop hosts that revoked us).
    public func refresh() async {
        var bases = Set(trust.all.map(\.apiBase))
        if bases.isEmpty { return }
        bases.insert("")
        for base in bases where trust.all.contains(where: { $0.apiBase == base }) {
            do {
                let list = try await api(for: base).hosts()
                let paired = trust.all.filter { $0.apiBase == base }.map(\.deviceID)
                Self.merge(list, pairedIDs: paired, into: &online)
                refreshError = nil
            } catch {
                refreshError = "Couldn't reach Farhand: \(error.localizedDescription)"
            }
        }
        rebuild()
    }

    /// Folds a server host list into the status map. A paired Mac the server didn't
    /// list (revoked, or its account changed) shows Offline instead of "Checking…" forever.
    nonisolated static func merge(_ list: [RemoteHost], pairedIDs: [String], into online: inout [String: (Bool, Date?)]) {
        for h in list {
            online[h.deviceID] = (h.online, h.lastSeenMs > 0 ? Date(timeIntervalSince1970: TimeInterval(h.lastSeenMs) / 1000) : nil)
        }
        let listed = Set(list.map(\.deviceID))
        for id in pairedIDs where !listed.contains(id) {
            online[id] = (false, online[id]?.1)
        }
    }

    public func forget(_ host: TrustedPeer) {
        trust.remove(host.deviceID)
        SnapshotStore.remove(hostID: host.deviceID)
    }

    // MARK: pairing

    public func startPairing(link: String) throws {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { throw PairingError.malformed }
        try startPairing(invite: PairingInvite(url: url))
    }

    public func startPairing(invite: PairingInvite) throws {
        activePairing?.cancel()
        let api = api(for: invite.apiBase)
        let transport = SignalingClient(hostID: invite.hostDeviceID, api: api)
        let p = ClientPairing(invite: invite, identity: identity, trust: trust, transport: transport, deviceName: deviceName)
        p.delegate = self
        activePairing = p
        pairing = .connecting
        p.start()
    }

    public func cancelPairing() {
        activePairing?.cancel()
        activePairing = nil
        pairing = .idle
    }

    // MARK: sessions

    public func makeSession(for host: TrustedPeer, options: FHSessionOptions = FHSessionOptions()) -> RemoteSessionModel {
        RemoteSessionModel(host: host, identity: identity, api: api(for: host.apiBase), options: options)
    }
}

extension ClientDirectory: ClientPairingDelegate {
    nonisolated public func pairing(_ pairing: ClientPairing, didChange phase: ClientPairingPhase) {
        MainActor.assumeIsolated { self.pairingChanged(pairing, phase) }
    }

    private func pairingChanged(_ p: ClientPairing, _ phase: ClientPairingPhase) {
        guard p === activePairing else { return }
        pairing = phase
        switch phase {
        case .paired, .rejected, .failed: activePairing = nil
        default: break
        }
    }
}
