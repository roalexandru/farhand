import AppKit
import Combine
import FarhandClient
import FarhandCore
import SwiftUI

/// Host-side pairing: QR (and copyable link) → matching code → Approve.
struct PairingView: View {
    @EnvironmentObject var host: HostController
    @Environment(\.dismiss) private var dismiss
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 20) {
            switch host.pairing {
            case .closed:
                ProgressView().tint(Theme.accent)
                Text("Preparing a pairing code…").foregroundStyle(Theme.textSecondary)
            case .showingCode(let invite, let expires):
                showCode(invite, expires)
            case .confirming(let name, _, let sas):
                confirm(name, sas)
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
        .onAppear { if case .closed = host.pairing { host.openPairing() } }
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
            Button("Copy link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(invite.url.absoluteString, forType: .string)
            }.buttonStyle(.link)
            Button("New code") { host.openPairing() }.buttonStyle(.link)
        }
    }

    @ViewBuilder private func confirm(_ name: String, _ sas: String) -> some View {
        Text("Pair with \(name)?").font(Theme.title())
        Text("Check that the same code is on both screens.").foregroundStyle(Theme.textSecondary)
        Text(Self.format(sas))
            .font(.system(size: 46, weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.accent)
            .padding(.vertical, 18).padding(.horizontal, 26)
            .farhandSurface()
            .accessibilityIdentifier("sas-code")
        Text("Only approve if you started this pairing. Approved devices can control this Mac.")
            .font(Theme.body(12)).foregroundStyle(Theme.textTertiary).multilineTextAlignment(.center)
        HStack(spacing: 12) {
            Button("Reject") { host.rejectPairing() }.keyboardShortcut(.cancelAction)
            Button("Approve") { host.approvePairing() }.buttonStyle(AccentButtonStyle()).keyboardShortcut(.defaultAction)
        }
    }

    static func format(_ sas: String) -> String {
        guard sas.count == 6 else { return sas }
        return "\(sas.prefix(3)) \(sas.suffix(3))"
    }
}
