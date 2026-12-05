import AppKit
import Combine
import FarhandClient
import FarhandCore
import SwiftUI

/// Host-side pairing: QR (and copyable link) → the user types the code shown
/// on the other device → Pair. The host never shows its own code, so a request
/// can't be approved by just pressing Return (security review F-03).
struct PairingView: View {
    @EnvironmentObject var host: HostController
    @Environment(\.dismiss) private var dismiss
    @State private var now = Date()
    @State private var typedCode = ""
    @FocusState private var codeFocused: Bool
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 20) {
            switch host.pairing {
            case .closed:
                ProgressView()
                Text("Preparing a pairing code…").foregroundStyle(Color.secondary)
            case .showingCode(let invite, let expires):
                showCode(invite, expires)
            case .confirming(let pending):
                confirm(pending)
            case .finished(let name):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(Color.green)
                Text("\(name) is paired").font(.title2.weight(.semibold))
                Text("It can now connect to this Mac from anywhere.").foregroundStyle(Color.secondary)
                Button("Done") { host.closePairing(); dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            case .failed(let msg):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(Color.red)
                Text(msg).multilineTextAlignment(.center).foregroundStyle(Color.primary)
                Button("Try Again") { host.openPairing() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(32)
        .background(CaptureShield())
        .frame(width: 420)
        .frame(minHeight: 300)
        .fixedSize(horizontal: false, vertical: true)
        // A finished or failed attempt stays on screen until the window closes; opening
        // it again (Pair New Device…) must start a new code, not show the old result.
        .onAppear {
            switch host.pairing {
            case .showingCode, .confirming: break
            default: host.openPairing()
            }
        }
        .onDisappear { if case .confirming = host.pairing { host.rejectPairing() }; host.closePairing() }
        .onReceive(tick) { now = $0 }
    }

    @ViewBuilder private func showCode(_ invite: PairingInvite, _ expires: Date) -> some View {
        // The window's title already says "Pair a Device".
        Text("Scan with Farhand on iPhone or iPad.\nFor another Mac, use Copy Link or AirDrop.")
            .font(.body).foregroundStyle(Color.secondary).multilineTextAlignment(.center)
        if let img = QRCode.image(invite.url.absoluteString, size: 240) {
            Image(nsImage: img).interpolation(.none).resizable().frame(width: 240, height: 240)
                .padding(12).background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("Pairing QR code")
        }
        let left = max(0, Int(expires.timeIntervalSince(now)))
        // The other device shows this ID before it pairs, to rule out a look-alike Mac.
        Text("This Mac · ID \(PendingPairing.fingerprint(deviceID: host.identity.deviceID))")
            .font(.callout.monospaced()).foregroundStyle(Color.secondary).textSelection(.enabled)
        HStack(spacing: 10) {
            Text("Expires in \(left / 60):\(String(format: "%02d", left % 60))")
                .monospacedDigit().foregroundStyle(Color.secondary).fixedSize()
            Spacer(minLength: 12)
            Button("New Code", systemImage: "arrow.clockwise") { host.openPairing() }
                .labelStyle(.iconOnly).help("New Code")
            // Both rotate the secret first, then hand over the new link (F-04).
            Button("Copy Link") { host.copyInviteLink { Self.copyConcealed($0.url.absoluteString) } }
            Button("AirDrop…") { host.copyInviteLink { Self.airDrop($0.url) } }
                .disabled(!Self.airDropAvailable)
        }
        .frame(width: 356)
    }

    @ViewBuilder private func confirm(_ p: PendingPairing) -> some View {
        // clientName is sanitized by HostService (no control/bidi characters, length-capped).
        Text("Pair with \(p.clientName)?").font(.title2.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2)
        Text("\(p.platform) · ID \(p.fingerprint)").font(.callout.monospaced()).foregroundStyle(Color.secondary)
        Text("Enter the code shown on \(p.clientName). Check that it shows the same ID.")
            .foregroundStyle(Color.secondary).multilineTextAlignment(.center)
        TextField("Code", text: $typedCode)
            .font(.system(size: 40, weight: .semibold, design: .monospaced))
            .multilineTextAlignment(.center)
            .textFieldStyle(.plain)
            .frame(width: 220)
            .padding(.vertical, 14)
            .background(Color(nsColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .focused($codeFocused)
            .accessibilityIdentifier("sas-entry")
            .onAppear { codeFocused = true }
            .onChange(of: typedCode) { _, new in
                let digits = Self.digits(new)
                if digits != new { typedCode = digits }
            }
        // Always laid out, so the window doesn't change height when it appears.
        Text("That code doesn't match. \(p.attemptsLeft) \(p.attemptsLeft == 1 ? "try" : "tries") left.")
            .font(.callout).foregroundStyle(Color.red)
            .opacity(p.lastAttemptWrong ? 1 : 0)
            .accessibilityHidden(!p.lastAttemptWrong)
        Text("Only pair devices you own. Paired devices can control this Mac.")
            .font(.callout).foregroundStyle(Color(nsColor: .tertiaryLabelColor)).multilineTextAlignment(.center)
        HStack(spacing: 12) {
            Button("Reject") { typedCode = ""; host.rejectPairing() }.keyboardShortcut(.cancelAction)
            // Deliberately no .keyboardShortcut(.defaultAction) and no onSubmit:
            // Return must never approve a pairing (F-03).
            Button("Pair") {
                host.approvePairing(code: typedCode)
                typedCode = ""
            }
            .buttonStyle(.borderedProminent)
            .disabled(typedCode.count != 6)
        }
    }

    /// Asks the window server to keep this window out of screenshots and recordings
    /// (`sharingType = .none`), from before it first draws. A second layer under
    /// ScreenCaptureMedia's own exclusion of this window by title, which is what Farhand's
    /// stream relies on (ScreenCaptureKit doesn't promise to honour the sharing type).
    private struct CaptureShield: NSViewRepresentable {
        final class Probe: NSView {
            override func viewWillMove(toWindow newWindow: NSWindow?) {
                super.viewWillMove(toWindow: newWindow)
                newWindow?.sharingType = .none
            }
        }
        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ view: Probe, context: Context) {}
    }

    /// "123456" -> "123 456" (also used by Your Macs to show this Mac's code when it pairs as a client).
    static func format(_ sas: String) -> String {
        guard sas.count == 6 else { return sas }
        return "\(sas.prefix(3)) \(sas.suffix(3))"
    }

    /// Keeps only ASCII digits, at most six.
    static func digits(_ s: String) -> String {
        String(s.filter { $0.isASCII && $0.isNumber }.prefix(6))
    }

    /// AirDrop only, not the whole share menu: it goes device to device, while Messages
    /// or Mail would leave the link on a server. An iPhone opens it in Farhand; a Mac
    /// opens the pairing page, whose address goes into Your Macs ▸ Add Mac.
    static var airDropAvailable: Bool { NSSharingService(named: .sendViaAirDrop) != nil }

    static func airDrop(_ url: URL) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [url]) else {
            NSSound.beep(); return
        }
        service.perform(withItems: [url])
    }

    /// Copies the invite link without exposing it more than needed (security review F-04):
    /// this Mac only (no Universal Clipboard), marked concealed and transient so clipboard
    /// managers skip it, and cleared after two minutes (the invite's lifetime) unless
    /// something else was copied.
    static func copyConcealed(_ s: String) {
        let pb = NSPasteboard.general
        _ = pb.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(s, forType: .string)
        // nspasteboard.org markers honoured by clipboard managers.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
        let written = pb.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            if NSPasteboard.general.changeCount == written { NSPasteboard.general.clearContents() }
        }
    }
}
