import FarhandClient
import FarhandCore
import SwiftUI

struct HomeView: View {
    @EnvironmentObject var directory: ClientDirectory
    @State private var scanning = false
    @State private var active: TrustedPeer?
    @State private var terminal: TrustedPeer?
    @AppStorage("forceRelay") private var forceRelay = false
    @AppStorage("swapCtrlCmd") private var swapCtrlCmd = false
    @State private var showSettings = Self.settingsRequested
    /// A Mac that removed this device was tapped: offer Forget instead of connecting.
    @State private var unpaired: TrustedPeer?
    /// The Mac whose settings sheet is open (card ⋯ menu).
    @State private var macSettings: ClientDirectory.HostRow?
    /// Forget… picked in a card's menu: asks first.
    @State private var forgetting: TrustedPeer?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if directory.hosts.isEmpty { empty }
                    // One column on a phone in portrait; more as the window widens
                    // (landscape, the open iPhone Duo, iPad).
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                        ForEach(directory.hosts) { row in
                            Button { open(row) } label: { HostCard(row: row, opensTerminal: MacPreferences.tapOpensTerminal(hostID: row.peer.deviceID)) }
                                .buttonStyle(.plain)
                                .overlay(alignment: .bottomTrailing) {
                                    HStack(spacing: 8) {
                                        if !row.unpaired { TerminalCardButton { open(row, terminal: true) } }
                                        Menu { actions(row) } label: { MoreCardButton() }
                                            .accessibilityLabel("More for \(row.peer.name)")
                                            .accessibilityIdentifier("mac-more")
                                    }
                                    .padding(HostCard.inset)
                                }
                                .contextMenu { actions(row) }
                        }
                    }
                    if let p = directory.trustProblem {
                        Text(p).font(Theme.body(12)).foregroundStyle(Theme.danger)
                            .accessibilityIdentifier("trust-problem")
                    }
                    if let e = directory.refreshError {
                        Text(e).font(Theme.body(12)).foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(20)
            }
            .fullScreenCover(item: $terminal) { peer in
                TerminalScreen(model: makeTerminalModel(peer)) { terminal = nil }
            }
            .modifier(TerminalDemoLaunch())
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Farhand")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { scanning = true } label: { Image(systemName: "qrcode.viewfinder") }
                        .accessibilityLabel("Pair a Mac")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                        .accessibilityIdentifier("open-settings")
                }
            }
            .refreshable { await directory.refresh() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            #if DEBUG
            // `-FarhandDemoUnlock`: the locked-Mac pill and the Unlock prompt, for screenshots.
            .fullScreenCover(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("-FarhandDemoUnlock"))) {
                DemoUnlockView()
            }
            // `-FarhandDemoSession`: the session bar alone, to try moving it.
            .fullScreenCover(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("-FarhandDemoSession"))) {
                DemoSessionView()
            }
            #endif
            // Keyed on scenePhase: a plain .task captures the launch-time value (often
            // .inactive) and would never poll, leaving hosts on "Checking…".
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    await directory.refresh()
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            .onChange(of: directory.hosts.map(\.peer.deviceID)) { Task { await directory.refresh() } }
        }
        .sheet(isPresented: $scanning) { PairSheet(isPresented: $scanning) }
        .sheet(item: $macSettings, onDismiss: { directory.reloadSnapshots() }) { row in MacSettingsSheet(row: row) }
        .confirmationDialog(
            forgetting.map { "Forget \($0.name)?" } ?? "",
            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
            titleVisibility: .visible,
            presenting: forgetting
        ) { peer in
            Button("Forget Mac", role: .destructive) { directory.forget(peer) }
        } message: { _ in
            Text("To connect again, pair it again.")
        }
        .confirmationDialog(
            unpaired.map { "\($0.name) is no longer paired" } ?? "",
            isPresented: Binding(get: { unpaired != nil }, set: { if !$0 { unpaired = nil } }),
            titleVisibility: .visible,
            presenting: unpaired
        ) { peer in
            Button("Forget Mac", role: .destructive) { directory.forget(peer) }
        } message: { _ in
            Text("This \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") was removed on that Mac. To connect again, pair it again.")
        }
        .sheet(isPresented: pairingSheetVisible) { PairSheet(isPresented: pairingSheetVisible, startScanning: false) }
        .fullScreenCover(item: $active, onDismiss: { directory.reloadSnapshots() }) { peer in
            SessionView(model: makeModel(peer)) { active = nil }
        }
    }

    /// A card's ⋯ menu (and its long-press menu).
    @ViewBuilder private func actions(_ row: ClientDirectory.HostRow) -> some View {
        if !row.unpaired {
            Button { open(row, terminal: false) } label: { Label("Connect", systemImage: "display") }
            Button { open(row, terminal: true) } label: { Label("Open Terminal", systemImage: "terminal") }
            Divider()
            Button { macSettings = row } label: { Label("Edit…", systemImage: "pencil") }
        }
        Button(role: .destructive) { forgetting = row.peer } label: { Label("Forget…", systemImage: "trash") }
    }

    /// Debug builds: `-FarhandOpenSettings` opens Settings at launch, for screenshots.
    private static var settingsRequested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-FarhandOpenSettings")
        #else
        false
        #endif
    }

    /// Show the confirm/code sheet when pairing started from a universal link.
    private var pairingSheetVisible: Binding<Bool> {
        Binding(get: {
            guard !scanning else { return false }
            if directory.pendingInvite != nil { return true }
            switch directory.pairing {
            case .connecting, .waitingForHost, .showCode: return true
            default: return false
            }
        }, set: { if !$0 { directory.cancelPairing() } })
    }

    /// A card or its terminal button was tapped. A Mac that is no longer paired offers
    /// Forget; otherwise, with "Require Face ID to Connect" on (globally or for this Mac),
    /// the owner is asked first. `terminal` nil: what tapping this Mac's card does.
    private func open(_ row: ClientDirectory.HostRow, terminal: Bool? = nil) {
        guard !row.unpaired else { unpaired = row.peer; return }
        let peer = row.peer
        let wantsTerminal = terminal ?? MacPreferences.tapOpensTerminal(hostID: peer.deviceID)
        Task {
            guard await ConnectGate.mayConnect(to: peer.name, hostID: peer.deviceID) else { return }
            if wantsTerminal { self.terminal = peer } else { active = peer }
        }
    }

    private func makeModel(_ peer: TrustedPeer) -> RemoteSessionModel {
        var o = FHSessionOptions()
        o.forceRelay = MacPreferences.resolved(.forceRelay, hostID: peer.deviceID, global: forceRelay)
        o.swapCtrlCmd = MacPreferences.resolved(.swapCtrlCmd, hostID: peer.deviceID, global: swapCtrlCmd)
        let model = directory.makeSession(for: peer, options: o)
        model.onDisconnect = MacPreferences.onDisconnect(hostID: peer.deviceID)
        return model
    }

    private func makeTerminalModel(_ peer: TrustedPeer) -> TerminalSessionModel {
        var o = FHSessionOptions()
        o.forceRelay = MacPreferences.resolved(.forceRelay, hostID: peer.deviceID, global: forceRelay)
        return TerminalSessionModel(host: peer, identity: directory.identity, api: directory.api(for: peer.apiBase), options: o)
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Image(systemName: "macbook.and.iphone").font(.system(size: 54)).foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("Control your Mac from anywhere").font(Theme.title(20)).multilineTextAlignment(.center)
            Text("Install Farhand on your Mac, choose Pair New Device… in its menu bar, then scan the code.")
                .font(Theme.body(15)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            Button("Scan Pairing Code") { scanning = true }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accentButton)
                .padding(.top, 4)
            // First-run disclosure, only while it's true (the switch is in Settings).
            if Telemetry.isEnabled { UsageDataNotice().padding(.top, 8) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

struct HostCard: View {
    let row: ClientDirectory.HostRow
    /// Tapping opens a terminal (Edit… › Tapping the Card).
    var opensTerminal = false
    /// The card's content inset; the buttons laid over the card (HomeView) use it, and
    /// the name leaves room for them.
    static let inset: CGFloat = 16
    static let buttonsWidth: CGFloat = 30 * 2 + 8

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            preview
            // Keeps the name legible over any snapshot.
            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.peer.name).font(Theme.font(18, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(1)
                    if let detail {
                        Text(detail).font(Theme.body(13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                }
                Spacer(minLength: Self.buttonsWidth)
            }
            .padding(Self.inset)
        }
        .frame(height: 190)
        .overlay(alignment: .topLeading) { statusPill.padding(12) }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.stroke))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        // A tile standing for the Mac's screen: dark in both appearances, like the session
        // itself, so the white name, the status pill and the placeholder all read the same.
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }

    /// The last frame of the previous session (row.snapshotDate makes the card redraw when
    /// a new one is saved), or a placeholder for a Mac never viewed on this device.
    @ViewBuilder private var preview: some View {
        // Stored already downscaled and blurred (SnapshotStore); blur again here so a
        // snapshot from an older build is never shown sharp (F-12).
        if let img = SnapshotStore.load(hostID: row.peer.deviceID) {
            Color.clear.overlay {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .blur(radius: 3, opaque: true)
                    .saturation(row.online == true ? 1 : 0.4)
                    // Remote desktops are often bright; dim so the pill and name stay readable.
                    .overlay(Color.black.opacity(0.22))
            }
            .clipped()
        } else {
            ZStack {
                LinearGradient(colors: [Theme.surfaceRaised, Theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(row.online == true ? Theme.accent.opacity(0.8) : Theme.textTertiary)
                    .offset(y: -14)
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            if row.online == nil {
                ProgressView().controlSize(.mini).tint(.white)
            } else {
                Circle().fill(row.online == true ? Theme.accent : Color.white.opacity(0.45)).frame(width: 7, height: 7)
            }
            Text(statusLabel).font(Theme.font(12, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(row.online == true ? 0.95 : 0.75))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.black.opacity(0.6), in: Capsule())
    }

    private var statusLabel: String {
        if row.unpaired { return ClientDirectory.HostRow.unpairedLabel }
        switch row.online {
        case true?: return "Online"
        case false?: return "Offline"
        case nil: return "Checking"
        }
    }

    private var detail: String? {
        if row.unpaired { return "Pair it again, or forget it" }
        switch row.online {
        case true?: return opensTerminal ? "Tap to open Terminal" : "Tap to connect"
        case false?: return row.lastSeen.map { "Last seen \($0.formatted(.relative(presentation: .named)))" }
        case nil: return nil
        }
    }
}

/// The ⋯ button on a host card: Connect, Open Terminal, Edit…, Forget….
struct MoreCardButton: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: TerminalCardButton.size, height: TerminalCardButton.size)
            .background(.white.opacity(0.14), in: Circle())
            .contentShape(Circle())
            .environment(\.colorScheme, .dark)
    }
}
