import AVFoundation
import FarhandClient
import FarhandCore
import SwiftUI
import UIKit

/// Scan the Mac's QR, then show the matching code while the Mac approves.
struct PairSheet: View {
    @EnvironmentObject var directory: ClientDirectory
    @Binding var isPresented: Bool
    var startScanning = true
    @State private var error: String?
    @State private var cameraDenied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                switch directory.pairing {
                case .idle, .failed, .rejected:
                    if startScanning { scanner } else { Spacer() }
                    if case .failed(let m) = directory.pairing { Text(m).foregroundStyle(Theme.danger).multilineTextAlignment(.center) }
                    if case .rejected = directory.pairing { Text("The Mac rejected the pairing.").foregroundStyle(Theme.danger) }
                    if let error { Text(error).foregroundStyle(Theme.danger) }
                case .connecting, .waitingForHost:
                    Spacer()
                    ProgressView().tint(Theme.accent)
                    Text("Contacting your Mac…").foregroundStyle(Theme.textSecondary)
                    Spacer()
                case .showCode(let sas):
                    Spacer()
                    Text("Check your Mac shows").font(Theme.body(16)).foregroundStyle(Theme.textSecondary)
                    Text(sas.count == 6 ? "\(sas.prefix(3)) \(sas.suffix(3))" : sas)
                        .font(.system(size: 48, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("sas-code")
                    Text("Then click Approve on the Mac.").foregroundStyle(Theme.textSecondary)
                    Spacer()
                case .paired(let peer):
                    Spacer()
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(Theme.accent)
                    Text("Paired with \(peer.name)").font(Theme.title())
                    Button("Done") { isPresented = false }.buttonStyle(AccentButtonStyle())
                    Spacer()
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
        .onChange(of: directory.pairing) { _, p in
            if case .showCode = p { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            if case .paired = p { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    @ViewBuilder private var scanner: some View {
        Text("Scan the code shown on your Mac").foregroundStyle(Theme.textSecondary)
        if cameraDenied {
            VStack(spacing: 12) {
                Text("Farhand needs the camera to scan the pairing code.").multilineTextAlignment(.center)
                Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            }
            .frame(maxWidth: .infinity, minHeight: 300)
            .farhandSurface()
        } else {
            QRScannerView { code in
                do { try directory.startPairing(link: code); error = nil } catch { self.error = "That isn't a Farhand pairing code." }
            } onDenied: { cameraDenied = true }
                .aspectRatio(1, contentMode: .fit)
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
        let out = AVCaptureMetadataOutput()
        guard session.canAddOutput(out) else { return }
        session.addOutput(out)
        out.setMetadataObjectsDelegate(self, queue: .main)
        out.metadataObjectTypes = [.qr]
        let s = session
        sessionQueue.async { s.startRunning() }
    }

    func stop() {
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
