import FarhandCore
import Foundation
import Sparkle

/// Sparkle auto-updates. Starts only when the build carries a feed URL and an
/// EdDSA public key (see docs/setup.md, "Sparkle").
@MainActor
final class Updater {
    private var controller: SPUStandardUpdaterController?
    private let delegate = UpdaterTelemetry()

    var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let key = info["SUPublicEDKey"] as? String ?? ""
        let feed = info["SUFeedURL"] as? String ?? ""
        return !key.isEmpty && !key.hasPrefix("$(") && !feed.isEmpty
    }

    func start() {
        guard isConfigured, controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}

/// Reports a failed update (download, signature, install) as error update_failed.
/// "No update available" and the user cancelling aren't failures.
final class UpdaterTelemetry: NSObject, SPUUpdaterDelegate {
    static let notFailures: Set<Int> = [
        Int(SUError.noUpdateError.rawValue),
        Int(SUError.installationCanceledError.rawValue),
        Int(SUError.installationAuthorizeLaterError.rawValue),
    ]

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let e = error as NSError
        guard e.domain == SUSparkleErrorDomain, !Self.notFailures.contains(e.code) else { return }
        Telemetry.error(.updateFailed)
    }
}
