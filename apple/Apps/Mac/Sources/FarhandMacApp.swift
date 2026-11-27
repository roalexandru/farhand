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
        do { identity = try DeviceIdentity.loadOrCreate() } catch {
            fatalError("Couldn't create the device key: \(error)")
        }
        self.identity = identity
        let name = Host.current().localizedName ?? "Mac"
        // Dev override: FARHAND_API_BASE env or `defaults write ai.pmnotes.farhand.mac apiBase http://localhost:8787/api/v1`.
        let override = ProcessInfo.processInfo.environment["FARHAND_API_BASE"] ?? UserDefaults.standard.string(forKey: "apiBase") ?? ""
        api = APIClient(baseURL: APIClient.base(from: override), identity: identity, deviceName: { name })
        host = HostController(identity: identity, api: api)
        host.service.apiBaseForInvites = override
        directory = ClientDirectory(identity: identity, deviceName: name)
    }

    func sessionModel(for hostID: String) -> RemoteSessionModel? {
        guard let peer = directory.trust.peer(hostID) else { return nil }
        var o = FHSessionOptions()
        o.swapCtrlCmd = UserDefaults.standard.bool(forKey: "client.swapCtrlCmd")
        o.forceRelay = UserDefaults.standard.bool(forKey: "client.forceRelay")
        return directory.makeSession(for: peer, options: o)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            NSApp.setActivationPolicy(.accessory)
            let s = AppServices.shared
            s.host.start()
            s.updater.start()
            if !UserDefaults.standard.bool(forKey: "onboarding.done") || !s.host.permissions.allGranted {
                DispatchQueue.main.async { OpenWindowBridge.open?("onboarding") }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppServices.shared.host.endSession(.user, now: true) }
    }
}

/// Lets AppKit code open SwiftUI windows by id.
@MainActor
enum OpenWindowBridge {
    static var open: ((String) -> Void)?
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
        .menuBarExtraStyle(.window)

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

        Window("Connect", id: "connect") {
            ConnectView().environmentObject(directory)
        }
        .windowResizability(.contentSize)

        WindowGroup("Remote", id: "remote", for: String.self) { $hostID in
            if let hostID, let model = AppServices.shared.sessionModel(for: hostID) {
                RemoteWindow(model: model)
                    .frame(minWidth: 640, minHeight: 400)
            } else {
                Text("This Mac is no longer paired.").padding(40)
            }
        }
        .defaultSize(width: 1280, height: 800)

        Settings {
            SettingsView().environmentObject(host)
        }
    }
}

/// Menu bar icon: teal-ish template normally, amber + device name while controlled.
struct MenuBarLabel: View {
    @ObservedObject var host: HostController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let peer = host.controllingPeer, host.isLive {
                HStack(spacing: 4) {
                    Image(nsImage: Self.amberIcon)
                    Text(peer.name)
                }
            } else {
                Image(systemName: host.paused ? "hand.raised.slash" : "hand.point.up.left")
            }
        }
        .onAppear { OpenWindowBridge.open = { openWindow(id: $0) } }
    }

    static let amberIcon: NSImage = {
        let cfg = NSImage.SymbolConfiguration(paletteColors: [NSColor(red: 0xF5 / 255, green: 0xA5 / 255, blue: 0x24 / 255, alpha: 1)])
        let img = NSImage(systemSymbolName: "hand.point.up.left.fill", accessibilityDescription: "Being controlled")?
            .withSymbolConfiguration(cfg) ?? NSImage()
        img.isTemplate = false
        return img
    }()
}
