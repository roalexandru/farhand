import Foundation
import IOKit.pwr_mgt

/// Holds one IOKit power assertion: by default keeps the display awake while a session
/// is live; with `PreventUserIdleSystemSleep` keeps the Mac reachable while hosting.
public final class SleepAssertion {
    private let type: String
    private var id: IOPMAssertionID = 0
    public private(set) var active = false

    public init(type: String = kIOPMAssertionTypePreventUserIdleDisplaySleep) { self.type = type }

    public func begin(reason: String = "Farhand remote session") {
        guard !active else { return }
        active = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             reason as CFString, &id) == kIOReturnSuccess
    }

    public func end() {
        guard active else { return }
        IOPMAssertionRelease(id)
        active = false
    }

    deinit { end() }
}
