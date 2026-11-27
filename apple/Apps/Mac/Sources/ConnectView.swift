import FarhandClient
import FarhandCore
import SwiftUI

/// Mac client: paired Macs, plus pairing with a link copied from another Mac.
struct ConnectView: View {
    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.openWindow) private var openWindow
    @State private var link = ""
    @State private var linkError: String?
    @AppStorage("client.swapCtrlCmd") private var swapCtrlCmd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect to a Mac").font(Theme.title())
            if directory.hosts.isEmpty {
                Text("No Macs yet. On the Mac you want to control, choose Pair New Device… and paste its link below.")
                    .font(Theme.body(13)).foregroundStyle(Theme.textSecondary)
            }
            ForEach(directory.hosts) { row in hostRow(row) }
            if let e = directory.refreshError { Text(e).font(Theme.body(11)).foregroundStyle(Theme.textTertiary) }
            Divider().overlay(Theme.stroke)
            pairSection
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(width: 460, height: 480)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .task {
            while !Task.isCancelled {
                await directory.refresh()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onChange(of: directory.hosts.map(\.peer.deviceID)) { Task { await directory.refresh() } }
        .onAppear { AppActivation.shared.windowOpened() }
        .onDisappear { AppActivation.shared.windowClosed() }
    }

    private func hostRow(_ row: ClientDirectory.HostRow) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer").font(.system(size: 22)).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.peer.name).font(.system(size: 15, weight: .semibold))
                Text(row.online == true ? "Online" : row.online == false ? "Offline" : "—")
                    .font(Theme.body(12)).foregroundStyle(row.online == true ? Theme.accent : Theme.textTertiary)
            }
            Spacer()
            Button("Connect") { openWindow(id: "remote", value: row.peer.deviceID) }
                .buttonStyle(AccentButtonStyle())
                .disabled(row.online == false)
        }
        .padding(12)
        .farhandSurface()
        .contextMenu { Button("Forget \(row.peer.name)", role: .destructive) { directory.forget(row.peer) } }
    }

    @ViewBuilder private var pairSection: some View {
        switch directory.pairing {
        case .idle, .failed, .rejected:
            Text("Pair with link").font(.system(size: 14, weight: .semibold))
            HStack {
                TextField("https://farhand.pmnotes.ai/pair#…", text: $link).textFieldStyle(.roundedBorder)
                Button("Pair") {
                    do { try directory.startPairing(link: link); linkError = nil } catch { linkError = "That link isn't a Farhand pairing link." }
                }.disabled(link.isEmpty)
            }
            if let linkError { Text(linkError).font(Theme.body(12)).foregroundStyle(Theme.danger) }
            if case .failed(let m) = directory.pairing { Text(m).font(Theme.body(12)).foregroundStyle(Theme.danger) }
            if case .rejected = directory.pairing { Text("The Mac rejected the pairing.").font(Theme.body(12)).foregroundStyle(Theme.danger) }
            Toggle("Use Ctrl as ⌘ (for PC keyboards)", isOn: $swapCtrlCmd).font(Theme.body(12))
        case .connecting, .waitingForHost:
            HStack { ProgressView().controlSize(.small); Text("Contacting the Mac…") }
            Button("Cancel") { directory.cancelPairing() }
        case .showCode(let sas):
            Text("Confirm on the other Mac that it shows").font(Theme.body(13))
            Text(PairingView.format(sas)).font(.system(size: 34, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.accent)
            Button("Cancel") { directory.cancelPairing() }
        case .paired(let peer):
            Label("Paired with \(peer.name)", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                .onAppear { link = "" }
        }
    }
}
