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
    }
}

@main
struct FarhandApp: App {
    @StateObject private var directory = Services.shared.directory
    @State private var pairingError: String?

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(directory)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onOpenURL { url in
                    // Universal link from the QR (https://farhand.pmnotes.ai/pair#…), scanned with the Camera app.
                    do { try directory.startPairing(link: url.absoluteString) } catch { pairingError = "That isn't a Farhand pairing code." }
                }
                .alert("Pairing", isPresented: Binding(get: { pairingError != nil }, set: { if !$0 { pairingError = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(pairingError ?? "") }
        }
    }
}
