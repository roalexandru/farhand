import AppKit
import ApplicationServices
import os

/// Opens the system Force Quit window ("Force Quit Applications").
///
/// macOS opens it only for ⌘⌥Esc typed on a real keyboard: the same keys posted as
/// CGEvents (HID or session tap, any event source) are ignored, while other system
/// shortcuts such as ⌘Space work (measured in a macOS 27.2.1 VM, 2026-11-28). So the
/// host presses the Apple menu's Force Quit… item through Accessibility instead. It
/// uses Finder's menu bar, because the front app's menus don't answer when that app
/// is hung, which is when people reach for Force Quit.
public enum ForceQuitPanel {
    private static let log = Logger(subsystem: "ai.pmnotes.farhand", category: "input")

    /// Returns true if the item was pressed. Main thread not required; takes ≲ 100 ms.
    @discardableResult
    public static func open() -> Bool {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            log.error("force quit: Finder isn't running")
            return false
        }
        finder.activate()
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 1.0)
        // Finder may need a moment to become active and publish its menu bar.
        for _ in 0..<20 {
            if let item = forceQuitItem(app) {
                let ok = AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                if !ok { log.error("force quit: pressing the menu item failed") }
                return ok
            }
            usleep(50_000)
        }
        log.error("force quit: menu item not found")
        return false
    }

    private static func attribute(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }

    private static func children(_ e: AXUIElement) -> [AXUIElement] {
        attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    /// The Apple menu entry whose shortcut is ⌘⌥Esc (titles are localized, the shortcut isn't).
    private static func forceQuitItem(_ app: AXUIElement) -> AXUIElement? {
        guard let barValue = attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(barValue) == AXUIElementGetTypeID() else { return nil }
        let bar = barValue as! AXUIElement
        guard let apple = children(bar).first, let menu = children(apple).first else { return nil }
        return children(menu).first { isForceQuit($0) }
    }

    private static func isForceQuit(_ item: AXUIElement) -> Bool {
        let key = attribute(item, kAXMenuItemCmdVirtualKeyAttribute) as? Int
        let char = attribute(item, kAXMenuItemCmdCharAttribute) as? String
        return isForceQuitShortcut(virtualKey: key, character: char)
    }

    static func isForceQuitShortcut(virtualKey: Int?, character: String?) -> Bool {
        virtualKey == 0x35 || character == "\u{1B}"
    }
}
