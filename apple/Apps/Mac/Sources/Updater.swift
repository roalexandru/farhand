import FarhandCore
import Foundation
import Sparkle

/// Sparkle auto-updates. Starts only when the build carries a feed URL and an
/// EdDSA public key (see docs/setup.md, "Sparkle").
///
/// Sparkle downloads updates in the background and, by default, installs them when the app
/// quits. A Mac host runs for weeks without quitting, so the updater takes over that step:
/// once an update is ready it waits until the app has been idle for two minutes (no session,
/// terminal, pairing, open window or setup guide; see IdleInstallGate), then installs it and
/// relaunches. Quitting still installs it too.
@MainActor
final class Updater {
    private var controller: SPUStandardUpdaterController?
    private let delegate = UpdaterDelegate()
    /// What counts as busy right now; set by AppServices.
    var activity: () -> IdleInstallGate.Activity = { IdleInstallGate.Activity() }
    private var gate = IdleInstallGate()
    private var pendingInstall: (() -> Void)?
    private var idleTimer: Timer?
    static let idleCheckInterval: TimeInterval = 30

    var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let key = info["SUPublicEDKey"] as? String ?? ""
        let feed = info["SUFeedURL"] as? String ?? ""
        return !key.isEmpty && !key.hasPrefix("$(") && !feed.isEmpty
    }

    func start() {
        guard isConfigured, controller == nil else { return }
        let c = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: nil)
        // Info.plist (SUAutomaticallyUpdate) is only the default: an install where the box
        // in Sparkle's update alert was unticked keeps that choice in its defaults. Turn
        // automatic updates on once for every install; later changes are respected.
        if !UserDefaults.standard.bool(forKey: Self.autoUpdateMigratedKey) {
            c.updater.automaticallyChecksForUpdates = true
            c.updater.automaticallyDownloadsUpdates = true
            UserDefaults.standard.set(true, forKey: Self.autoUpdateMigratedKey)
        }
        delegate.onReadyToInstall = { [weak self] install in self?.installWhenIdle(install) }
        c.startUpdater()
        controller = c
    }

    /// Called when a downloaded update is ready: install it at the first idle moment.
    private func installWhenIdle(_ install: @escaping () -> Void) {
        pendingInstall = install
        gate = IdleInstallGate()
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleCheckInterval, repeats: true) { _ in
            MainActor.assumeIsolated { AppServices.shared.updater.checkIdle() }
        }
        checkIdle()
    }

    private func checkIdle() {
        guard let install = pendingInstall else { idleTimer?.invalidate(); return }
        guard gate.shouldInstall(activity()) else { return }
        // Sparkle 2.3+ allows calling this again if termination gets cancelled, so keep
        // polling rather than dropping the handler.
        install()
    }

    private static let autoUpdateMigratedKey = "updates.autoInstallDefaultApplied"

    /// Settings ▸ About: "Install updates automatically".
    var automaticallyInstalls: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}

/// Hands Sparkle's install-now handler to the Updater, and reports a failed update
/// (download, signature, install) as error update_failed.
/// "No update available" and the user cancelling aren't failures.
final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    /// Receives Sparkle's "install now and relaunch" handler for an update that would
    /// otherwise wait for the app to quit.
    @MainActor var onReadyToInstall: ((@escaping () -> Void) -> Void)?

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated {
            guard let onReadyToInstall else { return false }
            onReadyToInstall(immediateInstallHandler)
            return true
        }
    }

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
