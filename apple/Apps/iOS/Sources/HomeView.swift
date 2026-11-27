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
                            Button { active = row.peer } label: { HostCard(row: row) }
                                .buttonStyle(.plain)
                                .overlay(alignment: .bottomTrailing) {
                                    TerminalCardButton { terminal = row.peer }.padding(.trailing, 40).padding(.bottom, 16)
                                }
                                .contextMenu {
                                    Button { terminal = row.peer } label: { Label("Open Terminal", systemImage: "terminal") }
                                    Button("Forget", role: .destructive) { directory.forget(row.peer) }
                                }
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
                    Menu {
                        Toggle("Use Ctrl as ⌘", isOn: $swapCtrlCmd)
                        Toggle("Always relay (testing)", isOn: $forceRelay)
                    } label: { Image(systemName: "gearshape") }
                }
            }
            .refreshable { await directory.refresh() }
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
        .sheet(isPresented: pairingSheetVisible) { PairSheet(isPresented: pairingSheetVisible, startScanning: false) }
        .fullScreenCover(item: $active) { peer in
            SessionView(model: makeModel(peer)) { active = nil }
        }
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

    private func makeModel(_ peer: TrustedPeer) -> RemoteSessionModel {
        var o = FHSessionOptions()
        o.forceRelay = forceRelay
        o.swapCtrlCmd = swapCtrlCmd
        return directory.makeSession(for: peer, options: o)
    }

    private func makeTerminalModel(_ peer: TrustedPeer) -> TerminalSessionModel {
        var o = FHSessionOptions()
        o.forceRelay = forceRelay
        return TerminalSessionModel(host: peer, identity: directory.identity, api: directory.api(for: peer.apiBase), options: o)
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Image(systemName: "macbook.and.iphone").font(.system(size: 54)).foregroundStyle(Theme.accent)
            Text("Control your Mac from anywhere").font(Theme.title(20))
            Text("Install Farhand on your Mac, choose Pair New Device… in its menu bar, then scan the code.")
                .font(Theme.body(14)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            Button("Scan pairing code") { scanning = true }.buttonStyle(AccentButtonStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

struct HostCard: View {
    let row: ClientDirectory.HostRow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Theme.surfaceRaised
                // Stored already downscaled and blurred (SnapshotStore); blur again here so a
                // snapshot from an older build is never shown sharp (F-12).
                if let img = SnapshotStore.load(hostID: row.peer.deviceID) {
                    Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .blur(radius: 8, opaque: true)
                } else {
                    Image(systemName: "desktopcomputer").font(.system(size: 40)).foregroundStyle(Theme.textTertiary)
                }
            }
            .frame(height: 150)
            .clipped()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.peer.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Text(status).font(Theme.body(12)).foregroundStyle(row.online == true ? Theme.accent : Theme.textTertiary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.textTertiary)
            }
            .padding(14)
        }
        .farhandSurface()
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }

    private var status: String {
        switch row.online {
        case true?: "Online"
        case false?: row.lastSeen.map { "Offline · seen \($0.formatted(.relative(presentation: .named)))" } ?? "Offline"
        case nil: "Checking…"
        }
    }
}
