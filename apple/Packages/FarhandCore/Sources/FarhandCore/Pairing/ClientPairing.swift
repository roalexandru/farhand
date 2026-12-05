import Foundation
import os

public enum ClientPairingPhase: Equatable, Sendable {
    case idle
    case connecting
    case waitingForHost
    case showCode(String)          // 6-digit code; the user types it on the Mac
    case paired(TrustedPeer)
    case rejected
    case failed(String)
}

public protocol ClientPairingDelegate: AnyObject {
    func pairing(_ pairing: ClientPairing, didChange phase: ClientPairingPhase)
}

/// Client side of QR pairing (protocol README §4).
public final class ClientPairing: NSObject, @unchecked Sendable {
    public let invite: PairingInvite
    public let identity: DeviceIdentity
    public let trust: TrustStore
    public weak var delegate: ClientPairingDelegate?
    public var delegateQueue: DispatchQueue = .main
    public let deviceName: String
    /// When true, a host-signed approval is not enough to trust the Mac: the user must
    /// also confirm on this device that they entered the code on their Mac (`confirmCode()`), otherwise
    /// nothing is added to the trust store (security review F-06). Set before `start()`.
    public var requireCodeConfirmation = false

    private let transport: SignalingTransport
    private let queue = DispatchQueue(label: "farhand.pairing")
    private let clientNonce = Data.random(16)
    private var requestSent = false
    /// SHA-256 of the request this client signed: what the Mac's replies must name (F-17).
    private var requestHash = Data()
    private var hostNonce: Data?
    private var codeConfirmed = false
    /// A verified, approved host held back until the user confirms the code.
    private var approvedPeer: TrustedPeer?
    private var timeout: DispatchWorkItem?
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "pairing")

    public private(set) var phase: ClientPairingPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            let p = phase
            delegateQueue.async { self.delegate?.pairing(self, didChange: p) }
        }
    }

    public init(invite: PairingInvite, identity: DeviceIdentity, trust: TrustStore, transport: SignalingTransport, deviceName: String) {
        self.invite = invite
        self.identity = identity
        self.trust = trust
        self.transport = transport
        self.deviceName = deviceName
        super.init()
        transport.transportDelegate = self
        // Proves to the server that this guest holds the invite (F-09/F-24).
        transport.windowToken = invite.windowToken
    }

    public func start() {
        queue.async {
            self.phase = .connecting
            self.transport.start()
            let t = DispatchWorkItem {
                switch self.phase {
                case .paired, .rejected, .failed: return
                default: self.finish(.failed("Pairing timed out. Show a new code on the Mac and try again."))
                }
            }
            self.timeout = t
            self.queue.asyncAfter(deadline: .now() + 120, execute: t)
        }
    }

    public func cancel() {
        queue.async { self.finish(.idle) }
    }

    /// The user confirmed on this device that the code matches the Mac's. Only meaningful
    /// while the code is showing; if the Mac already approved, this commits the pairing.
    public func confirmCode() {
        queue.async {
            guard case .showCode = self.phase else { return }
            self.codeConfirmed = true
            if let peer = self.approvedPeer { self.commit(peer) }
        }
    }

    private func commit(_ peer: TrustedPeer) {
        approvedPeer = nil
        // The store refuses to trust what it can't save (locked keychain, write error);
        // don't report success for a Mac that won't be trusted.
        guard trust.add(peer) else {
            finish(.failed(trust.problem?.message ?? "Couldn't save the paired Mac. Try pairing again."))
            return
        }
        finish(.paired(peer))
    }

    /// The Mac approved and we're only waiting on the user: the signaling link is no
    /// longer needed, so its closing (kick, expiry) must not fail the pairing.
    private var awaitingLocalConfirmation: Bool { approvedPeer != nil }

    private func finish(_ p: ClientPairingPhase) {
        approvedPeer = nil
        timeout?.cancel()
        transport.stop()
        phase = p
    }

    private func sendRequest() {
        guard !requestSent else { return }
        requestSent = true
        var info = FHDeviceInfo()
        info.deviceID = identity.deviceID
        info.keys = identity.keys
        info.name = deviceName
        info.platform = PlatformName.currentEnum
        info.appVersion = AppVersion.current
        var body = FHPairRequestBody()
        body.client = info
        body.hostDeviceID = invite.hostDeviceID
        body.clientNonce = clientNonce
        body.timestampMs = Clock.nowMs
        do {
            var m = FHPairingMessage()
            m.request = try PairingCrypto.makeRequest(body, identity: identity, inviteSecret: invite.inviteSecret)
            requestHash = PairingCrypto.requestHash(m.request.body)
            transport.sendPairing(to: invite.hostDeviceID, m)
            phase = .waitingForHost
        } catch {
            finish(.failed("Couldn't sign the request."))
        }
    }

    private func handle(_ relay: FHPairingRelay) {
        guard relay.fromDeviceID == invite.hostDeviceID else { return }
        switch relay.message.kind {
        case .challenge(let c)?:
            do {
                // Verified against the key from the QR code, never one from the server.
                let b = try PairingCrypto.verifyChallenge(c, hostEd25519: invite.hostEd25519)
                guard b.clientDeviceID == identity.deviceID, b.hostDeviceID == invite.hostDeviceID else { throw PairingError.malformed }
                // A challenge the Mac signed for another request (replayed by the server) is
                // not an answer to this one: ignore it and keep waiting for the real one.
                guard requestSent, PairingCrypto.ceremony(requestHash: b.requestHash, expectedRequestHash: requestHash,
                                                          hostBinds: invite.bindsCeremony) != .foreign else {
                    log.error("ignored a pairing challenge from another ceremony")
                    return
                }
                hostNonce = b.hostNonce
                let shared = try identity.sharedSecret(with: invite.hostX25519)
                let code = PairingCrypto.sas(sharedSecret: shared, inviteSecret: invite.inviteSecret, hostEd25519: invite.hostEd25519,
                                             clientEd25519: identity.ed25519Public, hostNonce: b.hostNonce, clientNonce: clientNonce)
                phase = .showCode(code)
            } catch {
                finish(.failed("The Mac's reply didn't verify."))
            }
        case .result(let r)?:
            guard let hostNonce, let b = try? PairingCrypto.verifyResult(r, hostEd25519: invite.hostEd25519),
                  b.clientDeviceID == identity.deviceID, b.hostDeviceID == invite.hostDeviceID else {
                return finish(.failed("The Mac's reply didn't verify."))
            }
            // An approval (or refusal) the Mac signed in an earlier ceremony must not decide
            // this one.
            guard PairingCrypto.ceremony(requestHash: b.requestHash, hostNonce: b.hostNonce, expectedRequestHash: requestHash,
                                         expectedHostNonce: hostNonce, hostBinds: invite.bindsCeremony) != .foreign else {
                log.error("ignored a pairing result from another ceremony")
                return
            }
            if b.approved {
                // Store the name the user saw and confirmed (the invite's), never the one in
                // the signed result: a hostile host could otherwise show one name in the link
                // and store another, e.g. that of the user's own Mac, sidestepping the
                // look-alike check on the confirm screen.
                let name = invite.hostName
                let peer = TrustedPeer(deviceID: invite.hostDeviceID, ed25519: invite.hostEd25519, x25519: invite.hostX25519,
                                       name: name, platform: FHPlatform.macos.rawValue,
                                       // The checked, canonical form, never the invite's raw text (F-33).
                                       apiBase: APIBasePolicy.allowed(invite.apiBase))
                if requireCodeConfirmation && !codeConfirmed {
                    approvedPeer = peer
                } else {
                    commit(peer)
                }
            } else {
                finish(.rejected)
            }
        default:
            break
        }
    }
}

extension ClientPairing: SignalingTransportDelegate {
    public func transport(_ transport: SignalingTransport, didChange state: SignalingState) {
        queue.async {
            switch state {
            case .connected(let role):
                if role == .pairingGuest || role == .client { self.sendRequest() }
            case .rejected:
                if self.awaitingLocalConfirmation { return }
                self.finish(.failed("The pairing code expired. Show a new one on the Mac."))
            default:
                break
            }
        }
    }

    public func transport(_ transport: SignalingTransport, didReceive frame: FHSignalingFrame) {
        queue.async {
            switch frame.kind {
            case .pairing(let p)?: self.handle(p)
            case .welcome(let w)?:
                if !w.hostOnline && !self.awaitingLocalConfirmation { self.finish(.failed("The Mac is offline.")) }
            case .kick?:
                if case .paired = self.phase { return }
                if self.awaitingLocalConfirmation { return }
                self.finish(.failed("The pairing window closed."))
            default: break
            }
        }
    }
}
