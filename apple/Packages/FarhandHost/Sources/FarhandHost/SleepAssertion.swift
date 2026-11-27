import Foundation
import IOKit.pwr_mgt

/// Keeps the display awake while a session is live.
public final class SleepAssertion {
    private var id: IOPMAssertionID = 0
    public private(set) var active = false

    public init() {}

    public func begin(reason: String = "Farhand remote session") {
        guard !active else { return }
        active = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id) == kIOReturnSuccess
    }

    public func end() {
        guard active else { return }
        IOPMAssertionRelease(id)
        active = false
    }

    deinit { end() }
}
