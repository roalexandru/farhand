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
                ProgressView().tint(Theme.accent)
                Text("Preparing a pairing code…").foregroundStyle(Theme.textSecondary)
            case .showingCode(let invite, let expires):
                showCode(invite, expires)
            case .confirming(let pending):
                confirm(pending)
            case .finished(let name):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(Theme.accent)
                Text("\(name) is paired").font(Theme.title())
                Text("It can now connect to this Mac from anywhere.").foregroundStyle(Theme.textSecondary)
                Button("Done") { host.closePairing(); dismiss() }.buttonStyle(AccentButtonStyle()).keyboardShortcut(.defaultAction)
            case .failed(let msg):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(Theme.danger)
                Text(msg).multilineTextAlignment(.center).foregroundStyle(Theme.textPrimary)
                Button("Try again") { host.openPairing() }.buttonStyle(AccentButtonStyle())
            }
        }
        .padding(32)
        .frame(width: 420, height: 520)
        .background(Theme.background)
        .preferredColorScheme(.dark)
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
        Text("Pair a device").font(Theme.title())
        Text("On your iPhone, open Farhand and scan this code.\nOn another Mac, choose Connect → Pair with link.")
            .font(Theme.body(13)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
        if let img = QRCode.image(invite.url.absoluteString, size: 240) {
            Image(nsImage: img).interpolation(.none).resizable().frame(width: 240, height: 240)
                .padding(12).background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("Pairing QR code")
        }
        let left = max(0, Int(expires.timeIntervalSince(now)))
        HStack(spacing: 14) {
            Text("Expires in \(left / 60):\(String(format: "%02d", left % 60))").font(Theme.mono(12)).foregroundStyle(Theme.textTertiary)
            // Rotates the secret, then copies the new link (F-04).
            Button("Copy link") { host.copyInviteLink { Self.copyConcealed($0.url.absoluteString) } }.buttonStyle(.link)
            Button("New code") { host.openPairing() }.buttonStyle(.link)
        }
    }

    @ViewBuilder private func confirm(_ p: PendingPairing) -> some View {
        // clientName is sanitized by HostService (no control/bidi characters, length-capped).
        Text("Pair with \(p.clientName)?").font(Theme.title()).multilineTextAlignment(.center).lineLimit(2)
        Text("\(p.platform) · ID \(p.fingerprint)").font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
        Text("Type the 6-digit code shown on the device you are pairing. Its screen also shows its ID: check that it matches the one above.")
            .foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
        TextField("000000", text: $typedCode)
            .font(.system(size: 40, weight: .semibold, design: .monospaced))
            .multilineTextAlignment(.center)
            .textFieldStyle(.plain)
            .frame(width: 220)
            .padding(.vertical, 14)
            .farhandSurface()
            .focused($codeFocused)
            .accessibilityIdentifier("sas-entry")
            .onAppear { codeFocused = true }
            .onChange(of: typedCode) { _, new in
                let digits = Self.digits(new)
                if digits != new { typedCode = digits }
            }
        if p.lastAttemptWrong {
            Text("That code doesn't match. \(p.attemptsLeft) \(p.attemptsLeft == 1 ? "try" : "tries") left.")
                .font(Theme.body(12)).foregroundStyle(Theme.danger)
        }
        Text("If the other device shows no code, or you didn't start this pairing, click Reject. Paired devices can control this Mac.")
            .font(Theme.body(12)).foregroundStyle(Theme.textTertiary).multilineTextAlignment(.center)
        HStack(spacing: 12) {
            Button("Reject") { typedCode = ""; host.rejectPairing() }.keyboardShortcut(.cancelAction)
            // Deliberately no .keyboardShortcut(.defaultAction) and no onSubmit:
            // Return must never approve a pairing (F-03).
            Button("Pair") {
                host.approvePairing(code: typedCode)
                typedCode = ""
            }
            .buttonStyle(AccentButtonStyle())
            .disabled(typedCode.count != 6)
        }
    }

    /// "123456" -> "123 456" (used by ConnectView to show this Mac's code when it pairs as a client).
    static func format(_ sas: String) -> String {
        guard sas.count == 6 else { return sas }
        return "\(sas.prefix(3)) \(sas.suffix(3))"
    }

    /// Keeps only ASCII digits, at most six.
    static func digits(_ s: String) -> String {
        String(s.filter { $0.isASCII && $0.isNumber }.prefix(6))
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
