import AppKit
import FarhandHost

/// Keeps the device in control away from Farhand's own security UI (security review S2,
/// F-27). Every event Farhand injects for a remote device is marked (`InjectedInput`);
/// marked events aimed at the windows below are dropped before any view or text field
/// sees them, so the pairing window (code field, Pair, Copy Link, AirDrop, New Code) and
/// the "being controlled" pill only answer to someone at this Mac. It is one of several
/// layers: no pairing starts while a device is in control (HostService), approving one
/// then needs Touch ID or the password (HostController), and the window is left out of
/// the stream. Input a remote device produces some other way (a script it starts on this
/// Mac that has its own Accessibility permission) isn't marked; those layers cover it.
@MainActor
enum InjectedInputGuard {
    /// Titles of the protected windows (also `ScreenCaptureMedia.privateWindowTitles`).
    static let protectedTitles: Set<String> = ["Pair a Device", "Farhand session indicator"]
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                                           .otherMouseDown, .otherMouseUp, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { isBlocked(event) } ? nil : event
        }
    }

    /// An injected event for a protected window. Key events go to the key window.
    static func isBlocked(_ event: NSEvent) -> Bool {
        guard InjectedInput.isInjected(event), let window = event.window else { return false }
        return protectedTitles.contains(window.title)
    }

    /// For actions outside those windows (Settings ▸ Devices, the Revoke alert): whether
    /// the click or key press being handled right now was injected.
    static var currentEventIsInjected: Bool { InjectedInput.isInjected(NSApp.currentEvent) }
}
