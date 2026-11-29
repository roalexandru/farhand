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
/// Plain system styling: follows light and dark mode like any Mac window.
struct MacsWindow: View {
    static let title = "Your Macs"

    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.openWindow) private var openWindow
    @State private var forgetting: TrustedPeer?

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 20)]

    var body: some View {
        VStack(spacing: 0) {
            if directory.hosts.isEmpty {
                ContentUnavailableView {
                    Label("No Macs", systemImage: "desktopcomputer")
                } description: {
                    Text("On the other Mac, choose Pair New Device… in Farhand's menu, copy the link and paste it below.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                        ForEach(RecentMacs.sorted(directory.hosts)) { row in
                            MacCard(row: row,
                                    connect: { openWindow(id: "remote", value: row.id) },
                                    terminal: { openWindow(id: "terminal", value: row.id) },
                                    forget: { forgetting = row.peer })
                        }
                    }
                    .padding(20)
                    if let p = directory.trustProblem { Text(p).font(.caption).foregroundStyle(.red).padding(.horizontal, 20) }
                }
            }
            AddMacPanel()
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
        }
        .frame(minWidth: 520, idealWidth: 720, minHeight: 380, idealHeight: 520)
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
            Text("You'll need to pair again to control it from this Mac.")
        }
    }
}

/// One Mac: snapshot, name, status, Connect and a ⋯ menu.
struct MacCard: View {
    let row: ClientDirectory.HostRow
    var connect: () -> Void
    var terminal: () -> Void
    var forget: () -> Void

    private var online: Bool { row.online == true }
    private var offline: Bool { row.online == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            preview
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(online ? Color.green : Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.peer.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            HStack(spacing: 6) {
                Button("Connect", action: connect)
                    .buttonStyle(.borderedProminent)
                    .disabled(offline)
                Button(action: terminal) { Image(systemName: "terminal") }
                    .help("Terminal")
                    .accessibilityLabel("Terminal on \(row.peer.name)")
                    .disabled(offline)
                Spacer(minLength: 0)
                Menu {
                    Button("Forget \(row.peer.name)…", role: .destructive, action: forget)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
            }
            .controlSize(.regular)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if !offline { connect() } }
        .contextMenu {
            Button("Connect", action: connect).disabled(offline)
            Button("Open Terminal", action: terminal).disabled(offline)
            Divider()
            Button("Forget \(row.peer.name)…", role: .destructive, action: forget)
        }
    }

    /// The last frame of the previous session (stored blurred and downscaled), or a
    /// plain placeholder for a Mac never viewed from here.
    @ViewBuilder private var preview: some View {
        if let img = SnapshotStore.load(hostID: row.peer.deviceID) {
            Color.clear.overlay {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .blur(radius: 3, opaque: true)
                    .saturation(online ? 1 : 0)
                    .opacity(offline ? 0.6 : 1)
            }
            .id(row.snapshotDate)
        } else {
            ZStack {
                Rectangle().fill(.quaternary)
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var detail: String {
        switch row.online {
        case true?: return "Online"
        case false?: return row.lastSeen.map { "Last seen \($0.formatted(.relative(presentation: .named)))" } ?? "Offline"
        case nil: return "Checking…"
        }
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
        Text("Pair with \(p.invite.hostName)?").font(.headline)
        Text("Key \(p.fingerprint)").font(.caption.monospaced()).foregroundStyle(.secondary)
        if p.alreadyPaired {
            Text("This Mac is already paired. Pairing again replaces it.").font(.callout).foregroundStyle(.secondary)
        } else if p.nameCollision {
            Text("You already paired a different Mac with this name. Only continue if you started pairing on that Mac just now.")
                .font(.callout).foregroundStyle(.red)
        }
        Text("Next, type the code shown here on the other Mac.").font(.callout).foregroundStyle(.secondary)
        HStack {
            Button("Pair") { directory.confirmPendingInvite() }.buttonStyle(.borderedProminent)
            Button("Cancel") { directory.declinePendingInvite() }
        }
    }

    @ViewBuilder private var phase: some View {
        switch directory.pairing {
        case .idle, .failed, .rejected:
            HStack(spacing: 8) {
                TextField("Add a Mac: paste its pairing link", text: $link)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(stage)
                Button("Pair", action: stage).disabled(link.isEmpty)
            }
            if let linkError { Text(linkError).font(.callout).foregroundStyle(.red) }
            if case .failed(let m) = directory.pairing { Text(m).font(.callout).foregroundStyle(.red) }
            if case .rejected = directory.pairing { Text("The Mac rejected the pairing.").font(.callout).foregroundStyle(.red) }
        case .connecting, .waitingForHost:
            HStack {
                ProgressView().controlSize(.small)
                Text("Contacting the Mac…")
                Spacer()
                Button("Cancel") { directory.cancelPairing() }
            }
        case .showCode(let sas):
            // The other Mac shows no code: the user types this one there (F-03).
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Type this code on the other Mac")
                    Text(PairingView.format(sas)).font(.system(size: 28, weight: .semibold, design: .monospaced))
                    // The other Mac shows this ID next to the request; matching it rules out a look-alike device.
                    Text("This Mac's ID: \(directory.ownFingerprint)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                if directory.requireCodeConfirmation && !directory.codeConfirmed {
                    // Nothing is trusted until the user vouches for this pairing here too (F-06).
                    Button("Cancel") { directory.cancelPairing() }
                    Button("I Entered It on My Mac") { directory.confirmPairingCode() }.buttonStyle(.borderedProminent)
                } else {
                    if directory.requireCodeConfirmation {
                        Text("Waiting for the other Mac…").font(.callout).foregroundStyle(.secondary)
                    }
                    Button("Cancel") { directory.cancelPairing() }
                }
            }
        case .paired(let peer):
            Label("Paired with \(peer.name)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .onAppear { link = "" }
        }
    }

    private func stage() {
        guard !link.isEmpty else { return }
        do { try directory.stageInvite(link: link); linkError = nil } catch { linkError = "That link isn't a Farhand pairing link." }
    }
}

#if DEBUG
/// Debug builds only (`-FarhandMacsDemo`): the card grid with made-up Macs, for UI work
/// on a machine with nothing paired. No network, no trust store.
struct MacsDemoGrid: View {
    private static func row(_ name: String, _ online: Bool?, seen: TimeInterval = 0) -> ClientDirectory.HostRow {
        let peer = TrustedPeer(deviceID: "demo-\(name)", ed25519: Data(), x25519: Data(), name: name, platform: FHPlatform.macos.rawValue)
        return ClientDirectory.HostRow(peer: peer, online: online, lastSeen: seen > 0 ? Date().addingTimeInterval(-seen) : nil)
    }

    private let rows = [row("Studio", true), row("Office iMac", true), row("Old MacBook", false, seen: 3 * 86400), row("Mac mini", nil)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 20)], alignment: .leading, spacing: 24) {
                ForEach(rows) { MacCard(row: $0, connect: {}, terminal: {}, forget: {}) }
            }
            .padding(20)
        }
        .frame(minWidth: 520, minHeight: 380)
    }
}
#endif
