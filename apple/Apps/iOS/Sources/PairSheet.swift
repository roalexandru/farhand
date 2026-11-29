import AVFoundation
import FarhandClient
import FarhandCore
import SwiftUI
import UIKit

/// Scan the Mac's QR (or confirm a link-opened invite), then show the code the user
/// types on the Mac to approve.
struct PairSheet: View {
    @EnvironmentObject var directory: ClientDirectory
    @Binding var isPresented: Bool
    var startScanning = true
    @State private var error: String?
    @State private var cameraDenied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let pending = directory.pendingInvite {
                    confirm(pending)
                } else {
                    switch directory.pairing {
                    case .idle, .failed, .rejected:
                        if startScanning { scanner } else { Spacer() }
                        if case .failed(let m) = directory.pairing { Text(m).foregroundStyle(Theme.danger).multilineTextAlignment(.center) }
                        if case .rejected = directory.pairing { Text("The Mac rejected the pairing.").foregroundStyle(Theme.danger) }
                        if let error { Text(error).foregroundStyle(Theme.danger) }
                    case .connecting, .waitingForHost:
                        Spacer()
                        ProgressView().tint(Theme.accentButton)
                        Text("Contacting your Mac…").foregroundStyle(Theme.textSecondary)
                        Spacer()
                    case .showCode(let sas):
                        Spacer()
                        // The Mac shows no code; the user types this one there (F-03).
                        Text("Type this code on your Mac to finish pairing")
                            .font(Theme.body(16)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        Text(sas.count == 6 ? "\(sas.prefix(3)) \(sas.suffix(3))" : sas)
                            .font(Theme.font(48, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.accent)
                            .accessibilityIdentifier("sas-code")
                        // The Mac shows this ID next to the request; matching it rules out a look-alike device.
                        Text("This iPhone's ID: \(directory.ownFingerprint)")
                            .font(Theme.mono(13)).foregroundStyle(Theme.textTertiary)
                        if directory.requireCodeConfirmation {
                            // Nothing is trusted until the user also vouches for the pairing here (F-06).
                            if directory.codeConfirmed {
                                Text("Waiting for your Mac…").foregroundStyle(Theme.textSecondary)
                            } else {
                                Text("Only continue if you're pairing with the Mac in front of you.")
                                    .foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                                Button("I Entered It on My Mac") { directory.confirmPairingCode() }
                                    .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accentButton)
                                    .accessibilityIdentifier("sas-confirm")
                            }
                        }
                        Spacer()
                    case .paired(let peer):
                        Spacer()
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(Theme.accent)
                        Text("Paired with \(peer.name)").font(Theme.title())
                        Button("Done") { isPresented = false }.buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accentButton)
                        Spacer()
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { directory.cancelPairing(); isPresented = false }
                }
            }
        }
        // Confirm and code steps fit half the screen; the camera needs the full sheet.
        .presentationDetents(startScanning ? [.large] : [.medium, .large])
        .onChange(of: directory.pairing) { _, p in
            if case .showCode = p { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            if case .paired = p { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    /// A pairing link was opened (universal link) or scanned/pasted in the app. Nothing has
    /// been sent yet: the user sees who it is for and must tap Pair before the app
    /// contacts the Mac (F-06).
    @ViewBuilder private func confirm(_ p: ClientDirectory.PendingInvite) -> some View {
        Spacer()
        Image(systemName: "desktopcomputer").font(.system(size: 54)).foregroundStyle(Theme.accent)
        Text("Pair with \(p.invite.hostName)?").font(Theme.title()).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("pair-confirm-name")
        Text("ID \(p.fingerprint)").font(Theme.mono(13)).foregroundStyle(Theme.textTertiary)
            .textSelection(.enabled)
        if p.alreadyPaired {
            Text("This Mac is already paired. Pairing again replaces it.")
                .font(Theme.body(15)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        } else if p.nameCollision {
            Text("You already paired a different Mac with this name. Only continue if you started pairing on your Mac just now.")
                .font(Theme.body(15)).foregroundStyle(Theme.danger).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        Text("Only pair if you just chose Pair New Device… on this Mac.")
            .font(Theme.body(15)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        Button("Pair") { directory.confirmPendingInvite() }
            .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accentButton)
            .accessibilityIdentifier("pair-confirm")
        Spacer()
    }

    @ViewBuilder private var scanner: some View {
        Text("Scan the code shown on your Mac").foregroundStyle(Theme.textSecondary)
        if cameraDenied {
            VStack(spacing: 12) {
                Text("Farhand needs the camera to scan the pairing code.").multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            }
            .frame(maxWidth: .infinity, minHeight: 300)
            .farhandSurface()
        } else {
            QRScannerView { code in
                // Staged like a universal link: the user confirms which Mac first (fingerprint, warnings).
                do { try directory.stageInvite(link: code); error = nil } catch { self.error = "That isn't a Farhand pairing code." }
            } onDenied: { cameraDenied = true }
                .aspectRatio(1, contentMode: .fit)
                // Stays a comfortable size on the open iPhone Duo and iPad.
                .frame(maxWidth: 420, maxHeight: 420)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.accent.opacity(0.6), lineWidth: 2))
        }
        Spacer()
    }
}

/// AVFoundation QR scanner.
struct QRScannerView: UIViewRepresentable {
    var onCode: (String) -> Void
    var onDenied: () -> Void

    func makeUIView(context: Context) -> ScannerUIView {
        let v = ScannerUIView()
        v.onCode = onCode
        v.onDenied = onDenied
        v.start()
        return v
    }

    func updateUIView(_ uiView: ScannerUIView, context: Context) {}

    static func dismantleUIView(_ uiView: ScannerUIView, coordinator: ()) { uiView.stop() }
}

final class ScannerUIView: UIView, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onDenied: (() -> Void)?
    private let session = AVCaptureSession()
    private var lastCode: String?
    private let sessionQueue = DispatchQueue(label: "farhand.scanner")
    /// Keeps the preview upright as the device rotates or the iPhone Duo unfolds.
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    private var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    func start() {
        preview.videoGravity = .resizeAspectFill
        preview.session = session
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { ok ? self.configure() : self.onDenied?() }
            }
        default: onDenied?()
        }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        let rc = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        rotation = rc
        applyRotation()
        rotationObservation = rc.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyRotation() }
        }
        let out = AVCaptureMetadataOutput()
        guard session.canAddOutput(out) else { return }
        session.addOutput(out)
        out.setMetadataObjectsDelegate(self, queue: .main)
        out.metadataObjectTypes = [.qr]
        let s = session
        sessionQueue.async { s.startRunning() }
    }

    private func applyRotation() {
        guard let rotation, let connection = preview.connection else { return }
        let angle = rotation.videoRotationAngleForHorizonLevelPreview
        if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
    }

    func stop() {
        rotationObservation = nil
        let s = session
        sessionQueue.async { s.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, code != lastCode else { return }
        lastCode = code
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onCode?(code)
    }
}
