import FarhandClient
import FarhandCore
import ImageIO
import FarhandHost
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
/// last frame seen and whether it's online. Like Screen Sharing: double-click or Return
/// connects, the toolbar acts on the selected Mac, the context menu has the rest. Pairing with a new Mac
/// takes over the same window (it shows a code, and this window is never captured).
/// Plain system styling: follows light and dark mode like any Mac window.
struct MacsWindow: View {
    static let title = "Your Macs"

    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.openWindow) private var openWindow
    @State private var forgetting: TrustedPeer?
    @State private var selection: String?
    @State private var adding = false
    @State private var search = ""
    @FocusState private var gridFocused: Bool

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 20)]

    /// A pasted link waiting to be checked, or a pairing under way.
    private var pairing: Bool {
        if adding || directory.pendingInvite != nil { return true }
        switch directory.pairing {
        case .connecting, .waitingForHost, .showCode: return true
        default: return false
        }
    }

    var body: some View {
        Group {
            if pairing {
                AddMacPane(adding: $adding)
            } else if directory.hosts.isEmpty {
                empty
            } else {
                grid
            }
        }
        .toolbar { if !pairing { toolbar } }
        .frame(minWidth: 520, idealWidth: 720, minHeight: 380, idealHeight: 520)
        .animation(.easeOut(duration: 0.15), value: pairing)
        .onReceive(NotificationCenter.default.publisher(for: .farhandAddMac)) { _ in adding = true }
        #if DEBUG
        .onAppear { if UserDefaults.standard.string(forKey: "FarhandDemoAddMac") == "entry" { adding = true } }
        #endif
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

    /// Nothing paired yet: the (+) tile, centered, and where the link comes from.
    private var empty: some View {
        VStack(spacing: 14) {
            AddMacTile { adding = true }
                .frame(width: 240, height: 150)
            Text("On the other Mac, choose Pair New Device… in Farhand and copy the link.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 300)
            if let p = directory.trustProblem { Text(p).font(.caption).foregroundStyle(.red) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Add Mac always; Terminal and Connect act on the selected Mac.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if !directory.hosts.isEmpty {
                Button("Open Terminal", systemImage: "terminal") { selectedRow.map(terminal) }
                    .help("Open Terminal")
                    .disabled(selectedRow?.online != true)
                Button("Connect", systemImage: "play.display") { selectedRow.map(connect) }
                    .help("Connect")
                    .disabled(selectedRow?.online != true)
            }
            Button("Add Mac", systemImage: "plus") { adding = true }
                .help("Add Mac")
        }
    }

    @ViewBuilder private var grid: some View {
        if shown.count > 6 || !search.isEmpty {
            cards.searchable(text: $search, placement: .toolbar, prompt: "Search")
        } else {
            cards
        }
    }

    private var cards: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                    ForEach(shown) { row in
                        MacCard(row: row, selected: selection == row.id,
                                select: { selection = row.id; gridFocused = true },
                                connect: { connect(row) },
                                terminal: { terminal(row) },
                                forget: { forgetting = row.peer })
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($gridFocused)
                .onKeyPress(keys: [.return]) { press in
                    guard let row = selectedRow else { return .ignored }
                    press.modifiers.contains(.option) ? terminal(row) : connect(row)
                    return .handled
                }
                .onKeyPress(keys: [.delete]) { press in
                    guard press.modifiers.contains(.command), let row = selectedRow else { return .ignored }
                    forgetting = row.peer
                    return .handled
                }
                .onKeyPress(keys: [.leftArrow, .upArrow]) { _ in move(-1) }
                .onKeyPress(keys: [.rightArrow, .downArrow]) { _ in move(1) }
                if shown.isEmpty {
                    Text("No Macs match “\(search)”.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 40)
                }
                if let p = directory.trustProblem { Text(p).font(.caption).foregroundStyle(.red) }
            }
            .padding(20)
        }
        .onTapGesture { selection = nil }
    }
}

extension MacsWindow {
    private var sorted: [ClientDirectory.HostRow] { RecentMacs.sorted(directory.hosts) }
    /// The cards on screen: every Mac, or those whose name matches the search.
    private var shown: [ClientDirectory.HostRow] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? sorted : sorted.filter { $0.peer.name.localizedStandardContains(q) }
    }
    private var selectedRow: ClientDirectory.HostRow? { shown.first { $0.id == selection } }

    private func connect(_ row: ClientDirectory.HostRow) {
        // That Mac removed this one: connecting can't work, so offer Forget.
        guard !row.unpaired else { forgetting = row.peer; return }
        guard row.online != false else { NSSound.beep(); return }
        openWindow(id: "remote", value: row.id)
    }

    private func terminal(_ row: ClientDirectory.HostRow) {
        guard !row.unpaired else { forgetting = row.peer; return }
        guard row.online != false else { NSSound.beep(); return }
        openWindow(id: "terminal", value: row.id)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let ids = shown.map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let i = selection.flatMap { ids.firstIndex(of: $0) } ?? (step > 0 ? -1 : ids.count)
        selection = ids[min(ids.count - 1, max(0, i + step))]
        return .handled
    }
}

/// One Mac: snapshot (or its kind of Mac), name and status.
struct MacCard: View {
    let row: ClientDirectory.HostRow
    var selected = false
    var select: () -> Void = {}
    var connect: () -> Void
    var terminal: () -> Void
    var forget: () -> Void
    private var online: Bool { row.online == true }
    private var offline: Bool { row.online == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            preview
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator),
                                  lineWidth: selected ? 2 : 1))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if row.online == nil {
                    ProgressView().controlSize(.mini).frame(width: 7, height: 7)
                } else {
                    Circle().fill(online ? Color.green : Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.peer.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { connect() }
        .onTapGesture { select() }
        .contextMenu {
            Button("Connect", action: connect).disabled(offline)
            Button("Open Terminal", action: terminal).disabled(offline)
            Divider()
            Button("Forget \(row.peer.name)…", role: .destructive, action: forget)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.peer.name), \(detail)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Connect", connect)
        .accessibilityAction(named: "Open Terminal", terminal)
        .accessibilityAction(named: "Forget", forget)
        .accessibilityAction { connect() }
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
                Rectangle().fill(.quinary)
                Image(systemName: MacKind.symbol(name: row.peer.name))
                    .font(.system(size: 34, weight: .ultraLight))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var detail: String {
        if row.unpaired { return ClientDirectory.HostRow.unpairedLabel }
        switch row.online {
        case true?: return "Online"
        case false?: return row.lastSeen.map { "Last seen \($0.formatted(.relative(presentation: .named)))" } ?? "Offline"
        case nil: return "Checking…"
        }
    }
}

/// Adding a Mac, in the whole Your Macs window (kept out of screen capture, and the code
/// shows here): paste the link, check which Mac it is (name, ID, look-alike warnings),
/// then type the code shown here on that Mac.
struct AddMacPane: View {
    @EnvironmentObject var directory: ClientDirectory
    @Binding var adding: Bool
    @State private var link = ""
    @State private var linkError: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let pending = directory.pendingInvite {
                confirm(pending)
            } else if case .showCode(let sas) = directory.pairing {
                code(sas)
            } else if adding, !inProgress {
                entry
            } else {
                contacting
            }
        }
        .frame(width: 380, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.15), value: directory.pairing)
    }

    private var inProgress: Bool {
        switch directory.pairing {
        case .connecting, .waitingForHost: return true
        default: return false
        }
    }

    private var entry: some View {
        Group {
            Text("Add a Mac").font(.title2.weight(.semibold))
            Text("On the other Mac, choose Pair New Device… in Farhand, then Copy Link.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Pairing link", text: $link)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit(stage)
                .onAppear { fieldFocused = true }
            Group {
                if let linkError { Text(linkError) }
                else if case .failed(let m) = directory.pairing { Text(m) }
                else if case .rejected = directory.pairing { Text("The Mac declined.") }
            }
            .font(.callout).foregroundStyle(.red)
            HStack {
                Spacer()
                Button("Cancel", action: cancelEntry).keyboardShortcut(.cancelAction)
                Button("Continue", action: stage).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(link.isEmpty)
            }
        }
    }

    /// A pasted link is staged first: nothing is sent until the user checks the Mac.
    @ViewBuilder private func confirm(_ p: ClientDirectory.PendingInvite) -> some View {
        Text("Pair with \(p.invite.hostName)?").font(.title2.weight(.semibold)).lineLimit(2)
        // The other Mac shows the same ID under its pairing code.
        Text("ID \(p.fingerprint)").font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        if p.alreadyPaired {
            Text("Already paired. Pairing again replaces it.").foregroundStyle(.secondary)
        } else if p.nameCollision {
            Text("Another Mac you paired has this name. Continue only if you just started pairing on it.")
                .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button("Cancel") { directory.declinePendingInvite(); cancelEntry() }.keyboardShortcut(.cancelAction)
            // No default action: pairing is a deliberate click.
            Button("Pair") { directory.confirmPendingInvite() }.buttonStyle(.borderedProminent)
        }
    }

    /// The other Mac shows no code: the user types this one there (F-03).
    @ViewBuilder private func code(_ sas: String) -> some View {
        Text("Enter this code on the other Mac").font(.title2.weight(.semibold))
        Text(PairingView.format(sas))
            .font(.system(size: 44, weight: .semibold, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        // The other Mac shows this ID next to the request; matching it rules out a look-alike device.
        Text("It should show this Mac's ID: \(directory.ownFingerprint)")
            .font(.callout).foregroundStyle(.secondary)
        HStack {
            Spacer()
            Button("Cancel") { directory.cancelPairing(); cancelEntry() }.keyboardShortcut(.cancelAction)
            if directory.requireCodeConfirmation && !directory.codeConfirmed {
                // Nothing is trusted until the user vouches for this pairing here too (F-06).
                Button("Done") { directory.confirmPairingCode() }.buttonStyle(.borderedProminent)
                    .help("I typed the code on the other Mac")
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var contacting: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Contacting the Mac…").foregroundStyle(.secondary)
            Button("Cancel") { directory.cancelPairing(); cancelEntry() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity)
    }

    private func stage() {
        guard !link.isEmpty else { return }
        do {
            try directory.stageInvite(link: link)
            linkError = nil
            link = ""
        } catch {
            linkError = "Not a Farhand pairing link."
        }
    }

    private func cancelEntry() {
        adding = false
        link = ""
        linkError = nil
    }
}

/// What kind of Mac a peer is, for its placeholder symbol. Pairing carries no model, so
/// this reads the name, which macOS sets to the model ("Alex's MacBook Air") by default.
enum MacKind {
    static func symbol(name: String) -> String {
        let n = name.lowercased()
        if n.contains("macbook") || n.contains("laptop") { return "laptopcomputer" }
        if n.contains("mini") { return "macmini" }
        if n.contains("studio") { return "macstudio" }
        if n.contains("mac pro") { return "macpro.gen3" }
        if n.contains("imac") { return "desktopcomputer" }
        return "display"
    }
}

/// The dashed (+) Add Mac tile: the empty state.
struct AddMacTile: View {
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 28, weight: .light))
                Text("Add Mac").font(.callout)
            }
            .foregroundStyle(hovering ? .primary : .secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(hovering ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Add Mac")
    }
}

#if DEBUG
/// Debug builds only: made-up Macs for screenshots and UI work (`-FarhandDemoMacs YES`,
/// `-FarhandMacsDemo`). No network, no trust store.
enum DemoData {
    static func row(_ name: String, _ online: Bool?, seen: TimeInterval = 0, platform: FHPlatform = .macos) -> ClientDirectory.HostRow {
        let peer = TrustedPeer(deviceID: "demo-" + name.replacingOccurrences(of: " ", with: "-"), ed25519: Data(), x25519: Data(), name: name, platform: platform.rawValue)
        return ClientDirectory.HostRow(peer: peer, online: online, lastSeen: seen > 0 ? Date().addingTimeInterval(-seen) : nil)
    }

    static let macs = [row("Mac mini", true), row("MacBook Pro", true), row("iMac", false, seen: 3 * 86400)]
    static let more = [row("Mac Studio", true), row("Mac Pro", false, seen: 9 * 86400),
                       row("iMac Pro", true), row("MacBook Air", true)]
    static let iPhone = TrustedPeer(deviceID: "demo-iphone", ed25519: Data(), x25519: Data(), name: "Alex's iPhone", platform: FHPlatform.ios.rawValue)
    static let iPad = TrustedPeer(deviceID: "demo-ipad", ed25519: Data(), x25519: Data(), name: "Alex's iPad", platform: FHPlatform.ios.rawValue)

    /// Made-up session history for Settings ▸ Devices.
    static var sessions: [HostSessionRecord] {
        func record(_ peer: TrustedPeer, _ kind: HostSessionRecord.Kind, ago: TimeInterval, minutes: Double, _ route: SessionStats.Route) -> HostSessionRecord {
            let start = Date().addingTimeInterval(-ago)
            return HostSessionRecord(id: "demo-\(Int(ago))", deviceID: peer.deviceID, deviceName: peer.name, kind: kind, start: start,
                                     end: start.addingTimeInterval(minutes * 60), route: route.rawValue)
        }
        return [record(iPhone, .screen, ago: 2 * 3600, minutes: 12, .relay), record(iPad, .screen, ago: 26 * 3600, minutes: 48, .lan),
                record(iPhone, .terminal, ago: 3 * 86400, minutes: 3, .internet)]
    }

    /// `-FarhandDemoPreviews <folder>`: `<Mac name>.png` in it becomes that Mac's preview,
    /// stored and blurred like a real one.
    static func loadPreviews(_ folder: String) {
        for row in macs {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(row.peer.name).png")
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            SnapshotStore.save(image, hostID: row.peer.deviceID)
        }
    }

    /// Applies the demo launch arguments (any `-Key value`, or `defaults write`).
    @MainActor static func apply(_ s: AppServices) {
        let d = UserDefaults.standard
        if d.bool(forKey: "FarhandDemoMacs") || d.string(forKey: "FarhandDemoMacs") == "many" {
            if let folder = d.string(forKey: "FarhandDemoPreviews") { loadPreviews(folder) }
            // "many": enough Macs for the search field.
            s.directory.showDemo(hosts: d.string(forKey: "FarhandDemoMacs") == "many" ? macs + more : macs)
            s.host.showDemo(clients: [iPhone, iPad], sessions: sessions)
        }
        switch d.string(forKey: "FarhandDemoAddMac") {
        case "confirm": s.directory.showDemo(hosts: nil, pending: ClientDirectory.demoPending(hostName: "Mac mini"))
        case "code": s.directory.showDemo(hosts: nil, phase: .showCode("482913"))
        case "connecting": s.directory.showDemo(hosts: nil, phase: .connecting)
        default: break
        }
        switch d.string(forKey: "FarhandDemoPairing") {
        case "confirming", "wrong":
            s.host.showDemo(pairing: .confirming(PendingPairing(clientName: "Alex's iPhone", clientID: "demo-iphone", platform: "iPhone",
                                                               fingerprint: "7F3A 91C2 0B4E 5D18", attemptsLeft: 2,
                                                               lastAttemptWrong: d.string(forKey: "FarhandDemoPairing") == "wrong")))
        case "finished": s.host.showDemo(pairing: .finished(clientName: "Alex's iPhone"))
        default: break
        }
        if d.string(forKey: "FarhandDemoSession") == "live" { s.host.showDemo(session: .live(peer: iPhone, since: Date())) }
        if let status = d.string(forKey: "FarhandDemoStatus") { s.host.showDemoStatus(status, peer: iPhone) }
    }
}

/// Debug builds only (`-FarhandMacsDemo`): the card grid with made-up Macs, for UI work
/// on a machine with nothing paired. No network, no trust store.
struct MacsDemoGrid: View {
    private let rows = DemoData.macs

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 20)], alignment: .leading, spacing: 24) {
                ForEach(rows) { MacCard(row: $0, selected: $0.peer.name == "Mac mini", connect: {}, terminal: {}, forget: {}) }
            }
            .padding(20)
        }
        .frame(minWidth: 520, minHeight: 380)
    }
}
#endif
