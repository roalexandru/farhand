import FarhandClient
import FarhandCore
import SwiftUI

/// When this Mac last opened a screen or terminal session to another Mac, so the menu
/// and the Your Macs window list the ones in use first.
@MainActor
enum RecentMacs {
    private static func key(_ id: String) -> String { "client.lastUsed.\(id)" }

    static func touch(_ hostID: String) {
        UserDefaults.standard.set(Date(), forKey: key(hostID))
    }

    static func lastUsed(_ hostID: String) -> Date? {
        UserDefaults.standard.object(forKey: key(hostID)) as? Date
    }

    static func forget(_ hostID: String) {
        UserDefaults.standard.removeObject(forKey: key(hostID))
    }

    /// Most recently used first, then Macs never used from here by name.
    static func sorted(_ rows: [ClientDirectory.HostRow]) -> [ClientDirectory.HostRow] {
        rows.sorted { a, b in
            let da = lastUsed(a.id), db = lastUsed(b.id)
            switch (da, db) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.peer.name.localizedStandardCompare(b.peer.name) == .orderedAscending
            }
        }
    }
}

/// The client side of the Mac app: every Mac this one can control, as cards with the
/// last frame seen, whether it's online, and Connect / Terminal. Pairing with a new Mac
/// happens at the bottom of the same window (it shows a code, so it's never captured).
struct MacsWindow: View {
    static let title = "Your Macs"

    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.openWindow) private var openWindow
    @State private var forgetting: TrustedPeer?

    private let columns = [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if directory.hosts.isEmpty {
                        emptyState
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                            ForEach(RecentMacs.sorted(directory.hosts)) { row in
                                MacCard(row: row,
                                        connect: { openWindow(id: "remote", value: row.id) },
                                        terminal: { openWindow(id: "terminal", value: row.id) },
                                        forget: { forgetting = row.peer })
                            }
                        }
                    }
                    if let p = directory.trustProblem { Text(p).font(Theme.body(11)).foregroundStyle(Theme.danger) }
                    if let e = directory.refreshError { Text(e).font(Theme.body(11)).foregroundStyle(Theme.textTertiary) }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().overlay(Theme.stroke)
            AddMacPanel()
                .padding(.horizontal, 24).padding(.vertical, 16)
                .background(Theme.surface)
        }
        .frame(minWidth: 560, idealWidth: 780, minHeight: 460, idealHeight: 600)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .task {
            while !Task.isCancelled {
                directory.retryTrustStoreIfNeeded()
                await directory.refresh()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onChange(of: directory.hosts.map(\.peer.deviceID)) { Task { await directory.refresh() } }
        .onAppear {
            directory.reloadSnapshots()
            AppActivation.shared.windowOpened()
        }
        .onDisappear { AppActivation.shared.windowClosed() }
        .alert(forgetting.map { "Forget \($0.name)?" } ?? "", isPresented: Binding(
            get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), presenting: forgetting) { peer in
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) {
                if directory.forget(peer) { RecentMacs.forget(peer.deviceID) }
            }
        } message: { _ in
            Text("You'll need to pair with it again to control it from this Mac.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.title).font(Theme.title(24))
            Text("Macs you can control from here. To let a device control this Mac, use Pair a New Device… in the menu bar.")
                .font(Theme.body(13)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "desktopcomputer").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.accent)
            Text("No Macs yet").font(.system(size: 16, weight: .semibold))
            Text("On the Mac you want to control, open Farhand's menu and choose Pair a New Device…, click Copy link, then paste the link below.")
                .font(Theme.body(13)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .farhandSurface()
    }
}

/// One Mac: snapshot, status, Connect, Terminal and a ⋯ menu.
struct MacCard: View {
    let row: ClientDirectory.HostRow
    var connect: () -> Void
    var terminal: () -> Void
    var forget: () -> Void
    @State private var hovering = false

    private var online: Bool { row.online == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            preview
                .frame(height: 136)
                .overlay(alignment: .topLeading) { statusPill.padding(10) }
                .clipped()
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.peer.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(Theme.body(12)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                HStack(spacing: 8) {
                    Button("Connect", action: connect)
                        .buttonStyle(AccentButtonStyle())
                        .disabled(row.online == false)
                    Button(action: terminal) { Image(systemName: "terminal").frame(width: 18, height: 18) }
                        .help("Open a terminal on \(row.peer.name)")
                        .accessibilityLabel("Terminal on \(row.peer.name)")
                        .disabled(row.online == false)
                    Spacer(minLength: 0)
                    Menu {
                        Button("Connect", action: connect).disabled(row.online == false)
                        Button("Open Terminal", action: terminal).disabled(row.online == false)
                        Divider()
                        Button("Forget \(row.peer.name)…", role: .destructive, action: forget)
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More for \(row.peer.name)")
                }
            }
            .padding(12)
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(hovering && online ? Theme.accent.opacity(0.5) : Theme.stroke))
        .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { if row.online != false { connect() } }
        .contextMenu {
            Button("Connect", action: connect).disabled(row.online == false)
            Button("Open Terminal", action: terminal).disabled(row.online == false)
            Divider()
            Button("Forget \(row.peer.name)…", role: .destructive, action: forget)
        }
    }

    /// The last frame of the previous session (stored blurred and downscaled), or a
    /// placeholder for a Mac never viewed from here.
    @ViewBuilder private var preview: some View {
        if let img = SnapshotStore.load(hostID: row.peer.deviceID) {
            Color.clear.overlay {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .blur(radius: 3, opaque: true)
                    .saturation(online ? 1 : 0.4)
                    .overlay(Color.black.opacity(0.22))
            }
            .id(row.snapshotDate)
        } else {
            ZStack {
                LinearGradient(colors: [Theme.surfaceRaised, Theme.background], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(online ? Theme.accent.opacity(0.8) : Theme.textTertiary)
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            if row.online == nil {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(online ? Theme.accent : Color.white.opacity(0.45)).frame(width: 7, height: 7)
            }
            Text(row.online == true ? "Online" : row.online == false ? "Offline" : "Checking")
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(online ? 0.95 : 0.75))
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(.black.opacity(0.6), in: Capsule())
    }

    private var detail: String {
        if row.online == false, let seen = row.lastSeen {
            return "Last seen \(seen.formatted(.relative(presentation: .named)))"
        }
        if let used = RecentMacs.lastUsed(row.id) {
            return "Used \(used.formatted(.relative(presentation: .named)))"
        }
        return row.online == false ? "Offline" : "Not used from this Mac yet"
    }
}

/// Pairing with another Mac by its link: paste, check which Mac it is, type the code
/// shown here on that Mac.
struct AddMacPanel: View {
    @EnvironmentObject var directory: ClientDirectory
    @State private var link = ""
    @State private var linkError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let pending = directory.pendingInvite {
                confirm(pending)
            } else {
                phase
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.2), value: directory.pairing)
    }

    /// A pasted link is staged first: the user sees which Mac (name, key fingerprint,
    /// look-alike warnings) before anything is sent.
    @ViewBuilder private func confirm(_ p: ClientDirectory.PendingInvite) -> some View {
        Text("Pair with \(p.invite.hostName)?").font(.system(size: 14, weight: .semibold))
        Text("Key \(p.fingerprint)").font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
        if p.alreadyPaired {
            Text("This Mac is already paired. Pairing again replaces it.").font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
        } else if p.nameCollision {
            Text("You already paired a different Mac with this name. Only continue if you started pairing on that Mac just now.")
                .font(Theme.body(12)).foregroundStyle(Theme.danger)
        }
        Text("Next, type the code shown here on the other Mac.").font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
        HStack {
            Button("Pair") { directory.confirmPendingInvite() }.buttonStyle(AccentButtonStyle())
            Button("Cancel") { directory.declinePendingInvite() }
        }
    }

    @ViewBuilder private var phase: some View {
        switch directory.pairing {
        case .idle, .failed, .rejected:
            HStack(spacing: 10) {
                Label("Add a Mac", systemImage: "plus.circle.fill")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                    .fixedSize()
                TextField("Paste a pairing link from the other Mac", text: $link)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(stage)
                Button("Pair", action: stage).disabled(link.isEmpty)
            }
            if let linkError { Text(linkError).font(Theme.body(12)).foregroundStyle(Theme.danger) }
            if case .failed(let m) = directory.pairing { Text(m).font(Theme.body(12)).foregroundStyle(Theme.danger) }
            if case .rejected = directory.pairing { Text("The Mac rejected the pairing.").font(Theme.body(12)).foregroundStyle(Theme.danger) }
        case .connecting, .waitingForHost:
            HStack {
                ProgressView().controlSize(.small)
                Text("Contacting the Mac…").font(Theme.body(13))
                Spacer()
                Button("Cancel") { directory.cancelPairing() }
            }
        case .showCode(let sas):
            // The other Mac shows no code: the user types this one there (F-03).
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Type this code on the other Mac").font(Theme.body(13))
                    Text(PairingView.format(sas)).font(.system(size: 30, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                    // The other Mac shows this ID next to the request; matching it rules out a look-alike device.
                    Text("This Mac's ID: \(directory.ownFingerprint)").font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                if directory.requireCodeConfirmation && !directory.codeConfirmed {
                    // Nothing is trusted until the user vouches for this pairing here too (F-06).
                    Button("Cancel") { directory.cancelPairing() }
                    Button("I Entered It on My Mac") { directory.confirmPairingCode() }.buttonStyle(AccentButtonStyle())
                } else {
                    if directory.requireCodeConfirmation {
                        Text("Waiting for the other Mac…").font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
                    }
                    Button("Cancel") { directory.cancelPairing() }
                }
            }
        case .paired(let peer):
            Label("Paired with \(peer.name). It's in the list above.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.accent)
                .onAppear { link = "" }
        }
    }

    private func stage() {
        guard !link.isEmpty else { return }
        do { try directory.stageInvite(link: link); linkError = nil } catch { linkError = "That link isn't a Farhand pairing link." }
    }
}
