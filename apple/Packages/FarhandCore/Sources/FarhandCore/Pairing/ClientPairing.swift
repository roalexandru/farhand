import Foundation
import os

public enum ClientPairingPhase: Equatable, Sendable {
    case idle
    case connecting
    case waitingForHost
    case showCode(String)          // matching 6-digit code; approve on the Mac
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

    private let transport: SignalingTransport
    private let queue = DispatchQueue(label: "farhand.pairing")
    private let clientNonce = Data.random(16)
    private var requestSent = false
    private var hostNonce: Data?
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

    private func finish(_ p: ClientPairingPhase) {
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
        info.appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        var body = FHPairRequestBody()
        body.client = info
        body.hostDeviceID = invite.hostDeviceID
        body.clientNonce = clientNonce
        body.timestampMs = Clock.nowMs
        do {
            var m = FHPairingMessage()
            m.request = try PairingCrypto.makeRequest(body, identity: identity, inviteSecret: invite.inviteSecret)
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
                hostNonce = b.hostNonce
                let shared = try identity.sharedSecret(with: invite.hostX25519)
                let code = PairingCrypto.sas(sharedSecret: shared, inviteSecret: invite.inviteSecret, hostEd25519: invite.hostEd25519,
                                             clientEd25519: identity.ed25519Public, hostNonce: b.hostNonce, clientNonce: clientNonce)
                phase = .showCode(code)
            } catch {
                finish(.failed("The Mac's reply didn't verify."))
            }
        case .result(let r)?:
            guard hostNonce != nil, let b = try? PairingCrypto.verifyResult(r, hostEd25519: invite.hostEd25519),
                  b.clientDeviceID == identity.deviceID else {
                return finish(.failed("The Mac's reply didn't verify."))
            }
            if b.approved {
                let peer = TrustedPeer(deviceID: invite.hostDeviceID, ed25519: invite.hostEd25519, x25519: invite.hostX25519,
                                       name: b.hostName.isEmpty ? invite.hostName : b.hostName, platform: FHPlatform.macos.rawValue,
                                       apiBase: invite.apiBase)
                trust.add(peer)
                finish(.paired(peer))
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
                if !w.hostOnline { self.finish(.failed("The Mac is offline.")) }
            case .kick?:
                if case .paired = self.phase { return }
                self.finish(.failed("The pairing window closed."))
            default: break
            }
        }
    }
}
