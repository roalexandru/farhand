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
    @State private var usageData = Telemetry.isEnabled
    @State private var confirmUsageOff = false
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
                        Toggle("Share usage data", isOn: Binding(get: { usageData }, set: { on in
                            if on {
                                usageData = true
                                Telemetry.setEnabled(true)
                            } else {
                                confirmUsageOff = true
                            }
                        }))
                        Link("Privacy", destination: AppTelemetry.privacyURL)
                    } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            .refreshable { await directory.refresh() }
            .onChange(of: swapCtrlCmd) { _, on in if on { Telemetry.feature(.ctrlCmdSwapOn) } }
            .onChange(of: forceRelay) { _, on in if on { Telemetry.feature(.alwaysRelayOn) } }
            .alert("Turn off usage data?", isPresented: $confirmUsageOff) {
                Button("Keep Sharing", role: .cancel) {}
                Button("Turn Off", role: .destructive) {
                    usageData = false
                    Telemetry.setEnabled(false)
                }
            } message: {
                Text("Farhand uses anonymous usage, quality and crash data to fix problems and improve connections. Security logging continues either way.")
            }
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
        .fullScreenCover(item: $active, onDismiss: { directory.reloadSnapshots() }) { peer in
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
            UsageDataNotice().padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

struct HostCard: View {
    let row: ClientDirectory.HostRow

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            preview
            // Keeps the name legible over any snapshot.
            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.peer.name).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(1)
                    if let detail {
                        Text(detail).font(Theme.body(13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .padding(16)
        }
        .frame(height: 190)
        .overlay(alignment: .topLeading) { statusPill.padding(12) }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.stroke))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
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
            Text(statusLabel).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(row.online == true ? 0.95 : 0.75))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.black.opacity(0.6), in: Capsule())
    }

    private var statusLabel: String {
        switch row.online {
        case true?: "Online"
        case false?: "Offline"
        case nil: "Checking"
        }
    }

    private var detail: String? {
        switch row.online {
        case true?: "Tap to connect"
        case false?: row.lastSeen.map { "Last seen \($0.formatted(.relative(presentation: .named)))" }
        case nil: nil
        }
    }
}
