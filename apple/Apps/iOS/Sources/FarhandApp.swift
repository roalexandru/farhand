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
        do { identity = try DeviceIdentity.loadOrCreate() } catch { fatalError("Couldn't create the device key: \(error)") }
        directory = ClientDirectory(identity: identity, deviceName: UIDevice.current.name)
        // Trust a Mac only after the user confirms the matching code here too (F-06).
        directory.requireCodeConfirmation = true
    }
}

@main
struct FarhandApp: App {
    @StateObject private var directory = Services.shared.directory
    @State private var pairingError: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(directory)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                // Universal link from the QR (https://farhand.pmnotes.ai/pair#…), scanned with the
                // Camera app. The link only stages the invite: PairSheet asks the user to confirm
                // before any network activity (security review F-06). Both callbacks may fire
                // for one link; staging the same invite twice is a no-op.
                .onOpenURL { openInvite($0) }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { openInvite(url) }
                }
                // A paired-Macs list that couldn't be unlocked at launch recovers here.
                .onChange(of: scenePhase) { _, p in if p == .active { directory.retryTrustStoreIfNeeded() } }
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
