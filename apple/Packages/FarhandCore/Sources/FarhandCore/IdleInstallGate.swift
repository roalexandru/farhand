import Foundation

/// Decides when a downloaded update may be installed right away (the app quits and
/// relaunches). A Mac host runs for weeks without quitting, so waiting for a quit would
/// leave it on an old version; relaunching in the middle of a session would cut someone off.
/// The rule: install only after the app has been idle for `quietPeriod` without a break.
public struct IdleInstallGate: Sendable {
    /// What would make a relaunch disruptive right now.
    public struct Activity: Equatable, Sendable {
        public var hostingSession: Bool
        public var terminalSession: Bool
        public var pairing: Bool
        public var windowsOpen: Bool
        public var guideOpen: Bool

        public init(hostingSession: Bool = false, terminalSession: Bool = false, pairing: Bool = false,
                    windowsOpen: Bool = false, guideOpen: Bool = false) {
            self.hostingSession = hostingSession
            self.terminalSession = terminalSession
            self.pairing = pairing
            self.windowsOpen = windowsOpen
            self.guideOpen = guideOpen
        }

        public var isBusy: Bool { hostingSession || terminalSession || pairing || windowsOpen || guideOpen }
    }

    public let quietPeriod: TimeInterval
    private var idleSince: Date?

    public init(quietPeriod: TimeInterval = 120) {
        self.quietPeriod = quietPeriod
    }

    /// Feed the current activity (on a timer); true once the app has been idle long enough.
    public mutating func shouldInstall(_ activity: Activity, now: Date = Date()) -> Bool {
        if activity.isBusy {
            idleSince = nil
            return false
        }
        let since = idleSince ?? now
        idleSince = since
        return now.timeIntervalSince(since) >= quietPeriod
    }
}
