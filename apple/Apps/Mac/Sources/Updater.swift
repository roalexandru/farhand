import Foundation
import Sparkle

/// Sparkle auto-updates. Starts only when the build carries a feed URL and an
/// EdDSA public key (see docs/setup.md, "Sparkle").
@MainActor
final class Updater {
    private var controller: SPUStandardUpdaterController?

    var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let key = info["SUPublicEDKey"] as? String ?? ""
        let feed = info["SUFeedURL"] as? String ?? ""
        return !key.isEmpty && !key.hasPrefix("$(") && !feed.isEmpty
    }

    func start() {
        guard isConfigured, controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}
