import AppKit
import FarhandClient
import FarhandCore
import FarhandHost
import SwiftUI

/// Process-wide services (one identity for both roles; separate trust stores).
@MainActor
final class AppServices {
    static let shared = AppServices()
    let identity: DeviceIdentity
    let api: APIClient
    let host: HostController
    let directory: ClientDirectory
    let updater = Updater()

    private init() {
        signal(SIGPIPE, SIG_IGN)
        let identity: DeviceIdentity
        let created: Bool
        do { (identity, created) = try DeviceIdentity.loadOrCreateReporting() } catch {
            Self.failLaunch(error)
        }
        self.identity = identity
        let name = Host.current().localizedName ?? "Mac"
        #if DEBUG
        // Dev override: FARHAND_API_BASE env or `defaults write ai.pmnotes.farhand.mac apiBase http://localhost:8787/api/v1`.
        let override = ProcessInfo.processInfo.environment["FARHAND_API_BASE"] ?? UserDefaults.standard.string(forKey: "apiBase") ?? ""
        #else
        // Release builds always use the production server: an env var or a default any
        // same-user process can write must not redirect the host (security review F-01).
        let override = ""
        #endif
        api = APIClient(baseURL: APIClient.base(from: override), identity: identity, deviceName: { name })
        host = HostController(identity: identity, api: api)
        // An install from before telemetry (onboarding done or devices paired) isn't a first launch.
        AppTelemetry.start(api: api, existingInstall: !created || UserDefaults.standard.bool(forKey: "onboarding.done"))
        host.service.apiBaseForInvites = override
        directory = ClientDirectory(identity: identity, deviceName: name)
        // Trust a paired Mac only after the user also confirms here, not on approval alone (F-06).
        directory.requireCodeConfirmation = true
        // An upgrade from a build that kept the key in a plaintext file (F-02) deletes it
        // and creates a new identity: existing pairings stop working. Say why.
        if created && DefaultKeyStore.removedLegacyIdentityFile {
            host.showNotice("Farhand now keeps this Mac's key in your keychain, so this Mac has a new identity. Pair your devices again, and remove the old entry on any Mac you control from here.")
        }
    }

    private var menuObserver: NSObjectProtocol?
    private var lastMenuRefresh = Date.distantPast

    /// The menu lists other Macs with their online state: refresh it when a menu opens
    /// (at most every 15 s), not on a timer.
    func refreshMacsWhenMenuOpens() {
        Task { await directory.refresh() }
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let s = AppServices.shared
                guard !s.directory.hosts.isEmpty, Date().timeIntervalSince(s.lastMenuRefresh) > 15 else { return }
                s.lastMenuRefresh = Date()
                Task { await s.directory.refresh() }
            }
        }
    }

    /// The device key can't be loaded or created. A key item that Farhand didn't create
    /// (planted by another app, F-01/F-02 follow-up) gets an explanation instead of a crash.
    private static func failLaunch(_ error: Error) -> Never {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Farhand can't start"
        if case .untrustedItem? = error as? KeyStoreError {
            alert.informativeText = "Your login keychain contains a Farhand key that Farhand didn't create, so it can't be trusted. Open Keychain Access, delete the items whose name starts with ai.pmnotes.farhand, and open Farhand again.\n\n\(error)"
        } else {
            alert.informativeText = "Farhand couldn't load or create this Mac's key. Make sure your login keychain is unlocked and open Farhand again.\n\n\(error)"
        }
        alert.runModal()
        exit(1)
    }

    func sessionModel(for hostID: String) -> RemoteSessionModel? {
        guard let peer = directory.trust.peer(hostID) else { return nil }
        RecentMacs.touch(hostID)
        var o = FHSessionOptions()
        o.swapCtrlCmd = UserDefaults.standard.bool(forKey: "client.swapCtrlCmd")
        o.forceRelay = UserDefaults.standard.bool(forKey: "client.forceRelay")
        return directory.makeSession(for: peer, options: o)
    }

    func terminalModel(for hostID: String) -> TerminalSessionModel? {
        guard let peer = directory.trust.peer(hostID) else { return nil }
        RecentMacs.touch(hostID)
        var o = FHSessionOptions()
        o.forceRelay = UserDefaults.standard.bool(forKey: "client.forceRelay")
        return TerminalSessionModel(host: peer, identity: identity, api: directory.api(for: peer.apiBase), options: o)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            NSApp.setActivationPolicy(.accessory)
            InjectedInputGuard.install()
            #if DEBUG
            // Screenshots in either appearance without changing the system: `-FarhandAppearance dark|light`.
            if let a = UserDefaults.standard.string(forKey: "FarhandAppearance") {
                NSApp.appearance = NSAppearance(named: a == "dark" ? .darkAqua : .aqua)
            }
            if ControlledOverlayDemo.requested { ControlledOverlayDemo.run(); return }
            // The privacy screen's cover, without a session: `-FarhandDemoPrivacy frosted|opaque`.
            if let p = UserDefaults.standard.string(forKey: "FarhandDemoPrivacy") { AppServices.shared.host.showDemoPrivacy(p); return }
            // A terminal window on a pretend local shell, for UI work: no host, no network.
            if ProcessInfo.processInfo.arguments.contains("-FarhandTerminalDemo") { OpenWindowBridge.request("terminal-demo"); return }
            if ProcessInfo.processInfo.arguments.contains("-FarhandMacsDemo") { OpenWindowBridge.request("macs-demo"); return }
            DemoData.apply(AppServices.shared)
            // A frozen host state for the menu bar item and menu: `-FarhandDemoStatus setup`.
            if UserDefaults.standard.string(forKey: "FarhandDemoStatus") != nil { return }
            // Any windows by scene id, without starting the host: `-FarhandDemoWindows onboarding,macs-demo`.
            if let list = UserDefaults.standard.string(forKey: "FarhandDemoWindows") {
                for id in list.split(separator: ",") { OpenWindowBridge.request(String(id)) }
                return
            }
            #endif
            let s = AppServices.shared
            s.host.start()
            s.refreshMacsWhenMenuOpens()
            #if DEBUG
            // Windows that need the running host (a real pairing QR): `-FarhandShowWindows pair,settings`.
            for id in (UserDefaults.standard.string(forKey: "FarhandShowWindows") ?? "").split(separator: ",") {
                OpenWindowBridge.request(String(id))
            }
            #endif
            s.updater.activity = {
                let host = s.host
                let pairing: Bool
                switch host.pairing {
                case .showingCode, .confirming: pairing = true
                default: pairing = false
                }
                return IdleInstallGate.Activity(
                    hostingSession: host.session != .idle, terminalSession: host.terminalActive, pairing: pairing,
                    windowsOpen: AppActivation.shared.hasOpenWindows, guideOpen: PermissionGuide.shared.isActive)
            }
            s.updater.start()
            if UserDefaults.standard.bool(forKey: "guide.resumeAccessibility") {
                PermissionGuide.shared.resumeIfNeeded()   // back from the Screen Recording relaunch
            } else if !UserDefaults.standard.bool(forKey: "onboarding.done") || !s.host.permissions.allGranted {
                OpenWindowBridge.request("onboarding")
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppServices.shared.host.endSession(.user, now: true) }
        AppTelemetry.flushBeforeExit()
    }
}

/// Lets AppKit code open SwiftUI windows by id.
@MainActor
enum OpenWindowBridge {
    /// Windows asked for before SwiftUI handed over `openWindow` (at launch the
    /// menu bar label may appear after applicationDidFinishLaunching).
    private static var pending: [String] = []

    static var open: ((String) -> Void)? {
        didSet {
            guard let open, !pending.isEmpty else { return }
            let ids = pending
            pending = []
            for id in ids { open(id) }
        }
    }

    static func request(_ id: String) {
        if let open { open(id) } else if !pending.contains(id) { pending.append(id) }
    }
}

@main
struct FarhandMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var host = AppServices.shared.host
    @StateObject private var directory = AppServices.shared.directory

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(host)
                .environmentObject(directory)
        } label: {
            MenuBarLabel(host: host)
        }
        .menuBarExtraStyle(.menu)

        Window("Set up Farhand", id: "onboarding") {
            OnboardingView().environmentObject(host)
                .onAppear { AppActivation.shared.windowOpened() }
                .onDisappear { AppActivation.shared.windowClosed() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        Window("Pair a Device", id: "pair") {
            PairingView().environmentObject(host)
                .onAppear { AppActivation.shared.windowOpened() }
                .onDisappear { AppActivation.shared.windowClosed() }
        }
        .windowResizability(.contentSize)

        Window(MacsWindow.title, id: "macs") {
            MacsWindow().environmentObject(directory)
        }
        .defaultSize(width: 780, height: 600)
        .commands { FarhandCommands() }

        WindowGroup("Remote", id: "remote", for: String.self) { $hostID in
            if let hostID, let model = AppServices.shared.sessionModel(for: hostID) {
                RemoteWindow(model: model)
                    .frame(minWidth: 640, minHeight: 400)
            } else {
                Text("This Mac is no longer paired.").padding(40)
            }
        }
        .defaultSize(width: 1280, height: 800)

        WindowGroup("Terminal", id: "terminal", for: String.self) { $hostID in
            if let hostID, let model = AppServices.shared.terminalModel(for: hostID) {
                TerminalWindow(model: model)
                    .frame(minWidth: 480, minHeight: 280)
            } else {
                Text("This Mac is no longer paired.").padding(40)
            }
        }
        .defaultSize(width: 820, height: 520)
        .windowToolbarStyle(.unifiedCompact)

        #if DEBUG
        Window("Terminal Demo", id: "terminal-demo") {
            TerminalWindow(model: TerminalSessionModel(hostName: "Mac mini") {
                DemoTerminalLink(script: ["ls", "colors"])
            })
        }
        .defaultSize(width: 820, height: 520)

        Window("Your Macs Demo", id: "macs-demo") {
            MacsDemoGrid()
        }
        .defaultSize(width: 720, height: 520)
        #endif

        Settings {
            SettingsView().environmentObject(host).environmentObject(directory)
        }
    }
}

/// What the menu bar icon says when nobody is controlling this Mac.
enum MenuBarState: Equatable {
    case reachable, connecting, attention, paused

    @MainActor init(_ host: HostController) {
        if host.paused { self = .paused; return }
        if !host.permissions.allGranted { self = .attention; return }
        switch host.signaling {
        case .connected: self = .reachable
        case .idle, .connecting, .reconnecting: self = .connecting
        case .rejected, .closed: self = .attention
        }
    }

    var label: String {
        switch self {
        case .reachable: "Farhand, sharing on"
        case .connecting: "Farhand, connecting"
        case .attention: "Farhand, needs attention"
        case .paused: "Farhand, sharing paused"
        }
    }
}

/// Menu bar icon, readable at a glance like the system's own items: the hand when this Mac
/// can be reached, dimmed while it connects, with a warning badge when it can't be reached
/// until something is done (setup, can't connect, offline), a slashed hand when paused,
/// and amber while controlled (who is controlling is in the menu and on the pill, not in
/// the shared menu bar).
struct MenuBarLabel: View {
    @ObservedObject var host: HostController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            if let peer = host.controllingPeer, host.isLive {
                Image(nsImage: Self.amberIcon)
                    .accessibilityLabel("Controlled from \(peer.name)")
            } else {
                Image(nsImage: Self.icon(for: MenuBarState(host)))
                    .accessibilityLabel(MenuBarState(host).label)
            }
        }
        .onAppear {
            OpenWindowBridge.open = { id in
                switch id {
                case "settings": openSettings(); NSApp.activate()
                case "about": AboutPanel.show(); NSApp.activate()
                default: openWindow(id: id)
                }
            }
        }
    }

    /// Template images (the menu bar tints them for light, dark and the highlight).
    static func icon(for state: MenuBarState) -> NSImage {
        switch state {
        case .reachable: return symbol("hand.point.up.left")
        case .connecting: return symbol("hand.point.up.left", alpha: 0.45)
        case .attention: return symbol("hand.raised.trianglebadge.exclamationmark", fallback: "exclamationmark.triangle")
        case .paused: return symbol("hand.raised.slash")
        }
    }

    private static func symbol(_ name: String, fallback: String? = nil, alpha: CGFloat = 1) -> NSImage {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        guard let base = (NSImage(systemSymbolName: name, accessibilityDescription: nil)
                          ?? fallback.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) })?
            .withSymbolConfiguration(cfg) else { return NSImage() }
        guard alpha < 1 else { base.isTemplate = true; return base }
        let img = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
            return true
        }
        img.isTemplate = true
        return img
    }

    static let amberIcon: NSImage = {
        let cfg = NSImage.SymbolConfiguration(paletteColors: [NSColor(red: 0xF5 / 255, green: 0xA5 / 255, blue: 0x24 / 255, alpha: 1)])
        let img = NSImage(systemSymbolName: "hand.point.up.left.fill", accessibilityDescription: "Being controlled")?
            .withSymbolConfiguration(cfg) ?? NSImage()
        img.isTemplate = false
        return img
    }()
}
