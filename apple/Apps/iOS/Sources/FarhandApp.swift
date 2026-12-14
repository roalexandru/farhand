import FarhandClient
import FarhandCore
import SwiftUI
import UIKit

@MainActor
final class Services {
    static let shared = Services()
    let identity: DeviceIdentity
    let directory: ClientDirectory

    private init() {
        signal(SIGPIPE, SIG_IGN)
        let created: Bool
        do { (identity, created) = try DeviceIdentity.loadOrCreateReporting() } catch { fatalError("Couldn't create the device key: \(error)") }
        directory = ClientDirectory(identity: identity, deviceName: UIDevice.current.name)
        // Trust a Mac only after the user confirms the matching code here too (F-06).
        directory.requireCodeConfirmation = true
        // A device key from before telemetry means an upgrade, not a first launch.
        AppTelemetry.start(api: directory.api(), existingInstall: !created)
        #if DEBUG
        // `-FarhandDemoMacs`: made-up Macs on the home screen, for screenshots and UI work.
        if ProcessInfo.processInfo.arguments.contains("-FarhandDemoMacs") {
            func row(_ name: String, _ online: Bool?) -> ClientDirectory.HostRow {
                ClientDirectory.HostRow(peer: TrustedPeer(deviceID: "0123456789abcdef\(name.count)", ed25519: Data(), x25519: Data(),
                                                          name: name, platform: FHPlatform.macos.rawValue), online: online)
            }
            let rows = [row("Mac mini", true), row("MacBook Pro", true), row("iMac", false)]
            // `FARHAND_DEMO_PREVIEWS=<folder>`: `<Mac name>.png` in it becomes that Mac's preview.
            if let folder = ProcessInfo.processInfo.environment["FARHAND_DEMO_PREVIEWS"] {
                for row in rows {
                    if let image = UIImage(contentsOfFile: "\(folder)/\(row.peer.name).png")?.cgImage {
                        SnapshotStore.save(image, hostID: row.peer.deviceID)
                    }
                }
            }
            directory.showDemo(hosts: rows)
        }
        #endif
    }
}

@main
struct FarhandApp: App {
    /// Refuses third-party keyboards app-wide (F-32).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var directory = Services.shared.directory
    @State private var pairingError: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(directory)
                // Follows the system Light/Dark appearance; the remote screen and the
                // terminal force dark themselves (SessionView, TerminalScreen).
                .tint(Theme.accent)
                // Universal link from the QR (https://farhand.pmnotes.ai/pair#…), scanned with the
                // Camera app. The link only stages the invite: PairSheet asks the user to confirm
                // before any network activity (security review F-06). Both callbacks may fire
                // for one link; staging the same invite twice is a no-op.
                .onOpenURL { openInvite($0) }
                #if DEBUG
                // Debug builds have no associated domains, so the Simulator can't open the
                // universal link. `SIMCTL_CHILD_FARHAND_DEBUG_INVITE=<link> xcrun simctl launch …`
                // stages it the same way, still behind the Pair confirmation.
                .task {
                    if let s = ProcessInfo.processInfo.environment["FARHAND_DEBUG_INVITE"], let u = URL(string: s) { openInvite(u) }
                }
                #endif
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { openInvite(url) }
                }
                // A paired-Macs list that couldn't be unlocked at launch recovers here.
                .onChange(of: scenePhase) { _, p in
                    if p == .active { directory.retryTrustStoreIfNeeded() }
                    if p == .background { AppTelemetry.flushInBackground() }
                }
                .alert("Pairing", isPresented: Binding(get: { pairingError != nil }, set: { if !$0 { pairingError = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(pairingError ?? "") }
        }
    }

    private func openInvite(_ url: URL) {
        do {
            try directory.receiveInviteLink(url)
        } catch ClientDirectory.InviteLinkError.busy {
            pairingError = "Finish or cancel the current pairing first."
        } catch {
            pairingError = "That isn't a Farhand pairing code."
        }
    }
}
