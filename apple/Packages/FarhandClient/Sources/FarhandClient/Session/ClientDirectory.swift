import CryptoKit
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
        /// When the card's snapshot was last written, so a card redraws once a session
        /// ends and saves a new one (the row would otherwise compare equal and be skipped).
        public var snapshotDate: Date?
        /// That Mac removed this device, or the pairing is gone from the service: it is
        /// shown as "No longer paired" with Forget, not as a Mac that is merely offline
        /// (F-34). Connecting can't work until it is paired again.
        public var unpaired: Bool
        /// The name the Mac gave itself; `peer.name` is the one shown (a name chosen on
        /// this device, `MacPreferences`, or this one).
        public var macName: String
        public var id: String { peer.deviceID }

        public init(peer: TrustedPeer, online: Bool? = nil, lastSeen: Date? = nil, snapshotDate: Date? = nil, unpaired: Bool = false,
                    macName: String? = nil) {
            self.peer = peer
            self.macName = macName ?? peer.name
            self.online = online
            self.lastSeen = lastSeen
            self.snapshotDate = snapshotDate
            self.unpaired = unpaired
        }

        public static let unpairedLabel = "No longer paired"
    }

    /// An invite that arrived by link and waits for the user to tap Pair. Nothing has
    /// touched the network yet (security review F-06).
    public struct PendingInvite: Identifiable, Equatable {
        public let invite: PairingInvite
        /// Short fingerprint of the Mac's signing key, for display.
        public let fingerprint: String
        /// Another paired Mac already uses this name (possible look-alike).
        public let nameCollision: Bool
        /// This exact Mac is already paired.
        public let alreadyPaired: Bool
        public var id: String { invite.hostDeviceID }
    }

    public enum InviteLinkError: Error, Equatable {
        /// A pairing is already running or waiting for confirmation; a link never interrupts it.
        case busy
    }

    @Published public private(set) var hosts: [HostRow] = []
    @Published public private(set) var pairing: ClientPairingPhase = .idle
    @Published public private(set) var refreshError: String?
    /// Set when the paired-Macs list couldn't be loaded or saved (tampered file moved aside,
    /// keychain locked, write failed). The store then fails closed; the UI shows this (F-01/F-34).
    @Published public private(set) var trustProblem: String?
    @Published public private(set) var pendingInvite: PendingInvite?
    /// The user confirmed on this device that they entered the code on the Mac (see `requireCodeConfirmation`).
    @Published public private(set) var codeConfirmed = false

    /// When true, a Mac is only trusted after the user also confirms the matching code
    /// here (`confirmPairingCode()`), not merely because the Mac approved.
    public var requireCodeConfirmation = false

    public let identity: DeviceIdentity
    public let trust: TrustStore
    /// This device's name as Macs see it (`DeviceName`: the owner's, else the system's).
    public var deviceName: String { DeviceName.current() }
    private var apis: [String: APIClient] = [:]
    private var activePairing: ClientPairing?
    private var online: [String: (Bool, Date?)] = [:]
    /// Paired Macs the service's last answer didn't list (replaced by every answer).
    private var unlistedHosts: [String: Set<String>] = [:]
    /// Macs that said so themselves, in a signed reject (until paired again or relaunch).
    private var rejectedBy: Set<String> = []
    private var observer: NSObjectProtocol?
    private var rejectObserver: NSObjectProtocol?
    /// Last failed save from `forget`, kept so a later rebuild doesn't hide it.
    private var saveProblem: String?

    public init(identity: DeviceIdentity, trust: TrustStore = .hosts(), deviceName: String) {
        self.identity = identity
        self.trust = trust
        DeviceName.registerSystemName(deviceName)
        super.init()
        rebuild()
        observer = NotificationCenter.default.addObserver(forName: TrustStore.didChange, object: trust, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        rejectObserver = NotificationCenter.default.addObserver(forName: ClientSession.hostSaidNotPaired, object: nil, queue: .main) { [weak self] note in
            guard let id = note.userInfo?[ClientSession.hostIDKey] as? String else { return }
            MainActor.assumeIsolated { self?.hostSaidNotPaired(id) }
        }
    }

    /// The Mac `hostID` refused this device as not paired (signed, for a session this
    /// device started): mark it, and don't keep a picture of its screen.
    func hostSaidNotPaired(_ hostID: String) {
        guard trust.peer(hostID) != nil, !rejectedBy.contains(hostID) else { return }
        rejectedBy.insert(hostID)
        SnapshotStore.remove(hostID: hostID)
        rebuild()
    }

    /// One API client per server (hosts paired through a dev server carry their own base).
    public func api(for apiBase: String = "") -> APIClient {
        let base = APIClient.base(from: Self.allowedAPIBase(apiBase))
        if let a = apis[base.absoluteString] { return a }
        let a = APIClient(baseURL: base, identity: identity, deviceName: { DeviceName.current() })
        apis[base.absoluteString] = a
        return a
    }

    /// The server an invite or a stored Mac may name: the official one, or in Debug
    /// builds one on this machine (`APIBasePolicy`, F-33). "" is the official server.
    nonisolated static func allowedAPIBase(_ apiBase: String) -> String {
        APIBasePolicy.allowed(apiBase)
    }

    private func rebuild() {
        #if DEBUG
        if let demoRows { hosts = Self.named(demoRows); return }
        #endif
        trustProblem = trust.problem?.message ?? saveProblem
        // Any host that left the trust store (forgotten, revoked elsewhere) loses its snapshot.
        SnapshotStore.prune(keeping: Set(trust.all.map(\.deviceID)))
        let all = trust.all
        rejectedBy.formIntersection(all.map(\.deviceID))
        let unpaired = unlistedHosts.values.reduce(into: rejectedBy) { $0.formUnion($1) }
        hosts = Self.named(Self.dedupedByName(all.map { p in
            let o = online[p.deviceID]
            let gone = unpaired.contains(p.deviceID)
            return HostRow(peer: p, online: gone ? false : o?.0, lastSeen: o?.1,
                           snapshotDate: SnapshotStore.modificationDate(hostID: p.deviceID), unpaired: gone)
        }))
    }

    /// Shows names chosen on this device (after de-duplicating by the Macs' own names).
    nonisolated static func named(_ rows: [HostRow], defaults: UserDefaults = .standard) -> [HostRow] {
        rows.map { r in
            var r = r
            if let n = MacPreferences.name(hostID: r.peer.deviceID, defaults: defaults) { r.peer.name = n }
            return r
        }
    }

    /// Names `host` on this device only; nil or empty goes back to the Mac's own name.
    public func rename(_ host: HostRow, to name: String?) {
        MacPreferences.setName(name, macName: host.macName, hostID: host.peer.deviceID)
        rebuild()
    }

    #if DEBUG
    private var demoRows: [HostRow]?

    /// Debug builds only: made-up Macs and pairing states for screenshots and UI work.
    /// Nothing is stored and nothing touches the network.
    public func showDemo(hosts rows: [HostRow]?, pending: PendingInvite? = nil, phase: ClientPairingPhase? = nil) {
        demoRows = rows
        if let rows { hosts = Self.named(rows) }
        if let pending { pendingInvite = pending }
        if let phase { pairing = phase }
    }

    public static func demoPending(hostName: String) -> PendingInvite {
        let invite = PairingInvite(hostDeviceID: "demo", hostEd25519: Data(repeating: 7, count: 32), hostX25519: Data(repeating: 9, count: 32),
                                   inviteSecret: Data(repeating: 1, count: 32), hostName: hostName)
        return pending(invite, trusted: [])
    }
    #endif

    /// Re-reads snapshot dates, e.g. right after a session ends and saved a new one.
    public func reloadSnapshots() { rebuild() }

    /// Re-pairing a Mac (reinstall, new identity) leaves the old entry behind under the
    /// same name. Show one card per name and platform: the online one, else the one seen
    /// most recently, else the newest pairing. The others stay trusted, just not listed.
    nonisolated static func dedupedByName(_ rows: [HostRow]) -> [HostRow] {
        func key(_ r: HostRow) -> String { "\(r.peer.platform)|\(r.peer.name.lowercased())" }
        func better(_ a: HostRow, than b: HostRow) -> Bool {
            if (a.online == true) != (b.online == true) { return a.online == true }
            let la = a.lastSeen ?? .distantPast, lb = b.lastSeen ?? .distantPast
            if la != lb { return la > lb }
            return a.peer.pairedAt > b.peer.pairedAt
        }
        var best: [String: HostRow] = [:]
        for r in rows {
            if let cur = best[key(r)], !better(r, than: cur) { continue }
            best[key(r)] = r
        }
        let keep = Set(best.values.map(\.id))
        return rows.filter { keep.contains($0.id) }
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
                // The server no longer lists these as paired with us (revoked on the Mac):
                // keep the entry, but don't keep a picture of its screen.
                let gone = Self.unlisted(list, pairedIDs: paired)
                for id in gone { SnapshotStore.remove(hostID: id) }
                unlistedHosts[base] = Set(gone)
                refreshError = nil
            } catch {
                refreshError = "Couldn't reach Farhand: \(error.localizedDescription)"
            }
        }
        rebuild()
    }

    /// Folds a server host list into the status map. A paired Mac the server didn't
    /// list (revoked, or its account changed) shows Offline instead of "Checking…" forever.
    nonisolated static func unlisted(_ list: [RemoteHost], pairedIDs: [String]) -> [String] {
        let listed = Set(list.map(\.deviceID))
        return pairedIDs.filter { !listed.contains($0) }
    }

    nonisolated static func merge(_ list: [RemoteHost], pairedIDs: [String], into online: inout [String: (Bool, Date?)]) {
        for h in list {
            online[h.deviceID] = (h.online, h.lastSeenMs > 0 ? Date(timeIntervalSince1970: TimeInterval(h.lastSeenMs) / 1000) : nil)
        }
        let listed = Set(list.map(\.deviceID))
        for id in pairedIDs where !listed.contains(id) {
            online[id] = (false, online[id]?.1)
        }
    }

    /// Removes `host` (always from memory). Returns false, and sets `trustProblem`, if the
    /// change couldn't be saved, since the Mac would then reappear after a relaunch.
    @discardableResult
    public func forget(_ host: TrustedPeer) -> Bool {
        let saved = trust.remove(host.deviceID)
        // Best effort: the local trust list is what guards sessions; this also drops the
        // pairing on the server so the Mac stops being listed and can't restore it.
        let api = api(for: host.apiBase)
        Task { try? await api.removeHost(hostID: host.deviceID) }
        SnapshotStore.remove(hostID: host.deviceID)
        SavedMacPasswords.delete(hostID: host.deviceID)
        MacPreferences.forget(hostID: host.deviceID)
        saveProblem = saved ? nil : "Farhand couldn't save the change to your paired Macs. \(host.name) may reappear after a restart."
        trustProblem = trust.problem?.message ?? saveProblem
        return saved
    }

    // MARK: pairing

    /// An invite link opened from outside the app (universal link). Validates it and
    /// stages it for confirmation: no network activity, no trust change, and a pairing
    /// already in progress is never cancelled. Call `confirmPendingInvite()` once the
    /// user taps Pair.
    public func receiveInviteLink(_ url: URL) throws {
        let invite = try PairingInvite(url: url)
        if let p = pendingInvite {
            if p.invite == invite { return }
            throw InviteLinkError.busy
        }
        guard activePairing == nil else { throw InviteLinkError.busy }
        pendingInvite = Self.pending(invite, trusted: trust.all)
    }

    public func confirmPendingInvite() {
        guard let p = pendingInvite else { return }
        pendingInvite = nil
        startPairing(invite: p.invite)
    }

    public func declinePendingInvite() {
        pendingInvite = nil
    }

    nonisolated static func pending(_ invite: PairingInvite, trusted: [TrustedPeer]) -> PendingInvite {
        let others = trusted.filter { $0.deviceID != invite.hostDeviceID }
        let name = invite.hostName.lowercased()
        return PendingInvite(invite: invite, fingerprint: fingerprint(invite.hostEd25519),
                             nameCollision: others.contains { $0.name.lowercased() == name },
                             alreadyPaired: trusted.contains { $0.deviceID == invite.hostDeviceID })
    }

    /// First 8 bytes of SHA-256 of the key, as four groups of four hex digits.
    nonisolated static func fingerprint(_ key: Data) -> String {
        let hex = SHA256.hash(data: key).prefix(8).map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { i in
            let a = hex.index(hex.startIndex, offsetBy: i)
            return String(hex[a..<hex.index(a, offsetBy: 4)])
        }.joined(separator: " ")
    }

    /// Explicit in-app action (QR scan, pasted link): validates the link and stages it
    /// for the same confirmation as a universal link, so the user always sees the Mac's
    /// key fingerprint and the already-paired / look-alike warnings before anything is
    /// sent. Unlike a link from outside, it replaces whatever was staged or running,
    /// since the user just asked for it here.
    public func stageInvite(link: String) throws {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { throw PairingError.malformed }
        let invite = try PairingInvite(url: url)
        if pendingInvite?.invite == invite { return }
        if activePairing != nil { cancelPairing() }
        pendingInvite = Self.pending(invite, trusted: trust.all)
    }

    /// This device's own short ID, in the format the Mac shows next to a pairing request
    /// (`PendingPairing.fingerprint`), so the user can check the request is this device.
    public var ownFingerprint: String { PendingPairing.fingerprint(deviceID: identity.deviceID) }

    /// Retries a paired-Macs list that couldn't be unlocked at launch (locked keychain).
    /// Call periodically and when the app becomes active; cheap when there's nothing to do.
    public func retryTrustStoreIfNeeded() {
        if trust.reloadIfKeyUnavailable() { saveProblem = nil }
        if trustProblem != (trust.problem?.message ?? saveProblem) { rebuild() }
    }

    public func startPairing(invite: PairingInvite) {
        pendingInvite = nil
        codeConfirmed = false
        activePairing?.cancel()
        let api = api(for: invite.apiBase)
        let transport = SignalingClient(hostID: invite.hostDeviceID, api: api)
        let p = ClientPairing(invite: invite, identity: identity, trust: trust, transport: transport, deviceName: deviceName)
        p.delegate = self
        p.requireCodeConfirmation = requireCodeConfirmation
        activePairing = p
        pairing = .connecting
        p.start()
    }

    public func cancelPairing() {
        pendingInvite = nil
        codeConfirmed = false
        activePairing?.cancel()
        activePairing = nil
        pairing = .idle
    }

    /// The user confirmed here that they typed this device's code on the Mac.
    public func confirmPairingCode() {
        guard let p = activePairing, case .showCode = pairing else { return }
        codeConfirmed = true
        p.confirmCode()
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
        case .paired(let peer):
            activePairing = nil
            // Paired (again): whatever said it wasn't is out of date.
            rejectedBy.remove(peer.deviceID)
            for base in unlistedHosts.keys { unlistedHosts[base]?.remove(peer.deviceID) }
            rebuild()
        case .rejected: activePairing = nil
        case .failed:
            activePairing = nil
            Telemetry.error(.pairingFailed)
        default: break
        }
    }
}
