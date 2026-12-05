import AppKit
import ApplicationServices
import E2EProtocol

/// Drives the Farhand Mac app the way a person would: its menu bar popup and its Pair a
/// Device window, through Accessibility.
enum FarhandUI {
    static let bundleID = "ai.pmnotes.farhand.mac"
    /// Set by main: takes the agent's floating target window off screen so it doesn't
    /// cover Farhand's windows.
    nonisolated(unsafe) static var hideTarget: () -> Void = {}

    static var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    static func state() -> FarhandState {
        guard let app = running else { return FarhandState(running: false, pid: nil, windows: [], bannerVisible: false) }
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier }
        let windows: [WindowInfo] = mine.compactMap { w in
            guard let b = w[kCGWindowBounds as String] as? [String: Double] else { return nil }
            return WindowInfo(layer: w[kCGWindowLayer as String] as? Int ?? 0,
                              bounds: Rect(x: b["X"] ?? 0, y: b["Y"] ?? 0, w: b["Width"] ?? 0, h: b["Height"] ?? 0))
        }
        // The amber pill is an NSPanel titled "Farhand session indicator" (ControlledOverlay);
        // AX lists it while it is ordered in. CGWindowList omits Farhand's windows here.
        let axWindows = AX.windows(AX.app(app.processIdentifier))
        let banner = axWindows.contains { AX.string($0, kAXTitleAttribute) == "Farhand session indicator" }
        let covers = axWindows.filter { AX.string($0, kAXTitleAttribute) == "Farhand privacy screen" }.count
        return FarhandState(running: true, pid: app.processIdentifier, windows: windows, bannerVisible: banner, privacyCovers: covers)
    }

    /// Farhand's menu bar item (its only item in the extras menu bar).
    private static func statusItem(_ ax: AXUIElement) -> AXUIElement? {
        guard let bar = AX.element(ax, "AXExtrasMenuBar") else { return nil }
        return AX.children(bar).first
    }

    /// The open menu (a native NSMenu: MenuBarExtra, menu style), if any.
    private static func openedMenu(_ ax: AXUIElement) -> AXUIElement? {
        guard let item = statusItem(ax) else { return nil }
        return AX.children(item).first { AX.role($0) == kAXMenuRole && !AX.children($0).isEmpty }
    }

    /// Opens the menu bar menu if needed and returns it.
    static func openMenu() throws -> AXUIElement {
        hideTarget()
        guard let app = running else { throw AgentError("Farhand isn't running") }
        let ax = AX.app(app.processIdentifier)
        if let m = openedMenu(ax) { return m }
        guard let item = statusItem(ax) else { throw AgentError("Farhand's menu bar item not found") }
        Mouse.click(AX.center(item) ?? .zero)
        if let m = AX.wait(3, { openedMenu(ax) }) { return m }
        AX.press(item)
        guard let m = AX.wait(2, { openedMenu(ax) }) else { throw AgentError("Farhand's menu didn't open") }
        return m
    }

    static func closeMenu() {
        guard let app = running else { return }
        let ax = AX.app(app.processIdentifier)
        guard let m = openedMenu(ax) else { return }
        AX.press(m, kAXCancelAction)
        if AX.wait(1, { openedMenu(ax) == nil ? true : nil }) == nil { Keyboard.escape() }
        _ = AX.wait(2) { openedMenu(ax) == nil ? true : nil }
    }

    /// A menu item by title anywhere under `menu` (submenus included).
    static func menuItem(_ menu: AXUIElement, _ title: String) -> AXUIElement? {
        AX.find(menu, depth: 8) { AX.role($0) == kAXMenuItemRole && AX.string($0, kAXTitleAttribute) == title }
    }

    /// Titles of the menu's own items, in order (status lines included; separators skipped).
    static func menuTitles(_ menu: AXUIElement) -> [String] {
        AX.children(menu).filter { AX.role($0) == kAXMenuItemRole }
            .compactMap { AX.string($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
    }

    /// The submenu of `item`, opening it by hovering if AppKit hasn't built it yet.
    static func submenu(_ item: AXUIElement) -> AXUIElement? {
        func child() -> AXUIElement? { AX.children(item).first { AX.role($0) == kAXMenuRole && !AX.children($0).isEmpty } }
        if let m = child() { return m }
        if let p = AX.center(item) { Mouse.move(p) }
        return AX.wait(2, child)
    }

    static func pairWindow() -> AXUIElement? {
        guard let app = running else { return nil }
        return AX.windows(AX.app(app.processIdentifier)).first { AX.string($0, kAXTitleAttribute) == "Pair a Device" }
    }

    /// Opens Pair a Device, presses Copy Link (which rotates the secret) and returns the link.
    static func pairingLink() throws -> String {
        if pairWindow() == nil {
            let menu = try openMenu()
            guard let b = menuItem(menu, "Pair New Device…") else { closeMenu(); throw AgentError("no Pair New Device… item") }
            AX.press(b)
        }
        guard let w = AX.wait(5, { pairWindow() }) else { throw AgentError("Pair a Device didn't open") }
        // Leftovers of an earlier run: a request waiting for its code, a result screen.
        for label in ["Reject", "Try Again", "Done"] {
            if let b = AX.button(in: w, labeled: label) {
                AX.press(b)
                RunLoop.current.run(until: Date().addingTimeInterval(0.8))
                if label == "Done" {
                    // Wait for the result window to go away, then start a new pairing.
                    _ = AX.wait(3) { pairWindow() == nil ? true : nil }
                    return try pairingLink()
                }
            }
        }
        if AX.button(in: w, labeled: "Copy Link") == nil, let b = AX.button(in: w, labeled: "New Code") { AX.press(b) }
        guard let copy = AX.wait(10, { AX.button(in: w, labeled: "Copy Link") }) else { throw AgentError("no Copy Link button") }
        let before = NSPasteboard.general.changeCount
        AX.press(copy)
        guard let link = AX.wait(5, { () -> String? in
            guard NSPasteboard.general.changeCount != before else { return nil }
            return NSPasteboard.general.string(forType: .string)
        }) else { throw AgentError("the link never reached the clipboard") }
        return link
    }

    static func pairTexts() -> [String] {
        guard let w = pairWindow() else { return [] }
        return AX.texts(w)
    }

    /// Types the client's code into the confirm screen and presses Pair.
    static func approve(_ code: String) throws {
        guard let w = pairWindow() else { throw AgentError("Pair a Device isn't open") }
        guard let field = AX.wait(10, { AX.find(w) { AX.string($0, kAXIdentifierAttribute) == "sas-entry" } }) else {
            throw AgentError("no code field (not confirming)")
        }
        // Farhand is a menu bar app (no Dock icon): activating it doesn't reliably move key
        // focus, so click the field like a person would.
        hideOtherApps()
        hideTarget()
        bringToFront(w)
        Mouse.click(AX.center(field) ?? .zero)
        _ = AX.set(field, kAXFocusedAttribute, kCFBooleanTrue)
        // Never type anywhere else (a Finder rename, a password prompt): only into the field.
        guard AX.wait(3, { AX.focusedIdentifier() == "sas-entry" ? true : nil }) != nil else {
            throw AgentError("the code field didn't take focus (focused: \(AX.focusedIdentifier() ?? "nothing")); not typing")
        }
        Keyboard.backspace(12) // a previous wrong code may still be in the field
        Keyboard.type(code)
        guard let pair = AX.wait(3, { () -> AXUIElement? in
            guard let b = AX.button(in: w, labeled: "Pair"), AX.attr(b, kAXEnabledAttribute) as? Bool == true else { return nil }
            return b
        }) else { throw AgentError("Pair stayed disabled after typing the code") }
        AX.press(pair)
    }

    /// Hides every other app with windows (Finder, TextEdit…) so nothing covers Farhand's
    /// windows or the agent's target window.
    static func hideOtherApps() {
        let me = ProcessInfo.processInfo.processIdentifier
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular
            && a.processIdentifier != me && a.bundleIdentifier != bundleID {
            a.hide()
        }
    }

    /// Makes Farhand the active app and `window` its front window, so clicks and keys
    /// reach it rather than whatever was in front (Finder, TextEdit).
    static func bringToFront(_ window: AXUIElement) {
        guard let app = running else { return }
        _ = AX.set(AX.app(app.processIdentifier), kAXFrontmostAttribute, kCFBooleanTrue)
        AX.press(window, kAXRaiseAction)
        _ = AX.set(window, kAXMainAttribute, kCFBooleanTrue)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    }

    static func closePair() {
        guard let w = pairWindow() else { return }
        if let done = AX.button(in: w, labeled: "Done") { AX.press(done); return }
        if let close = AX.element(w, kAXCloseButtonAttribute) { AX.press(close) }
    }

    /// Revokes the named devices (all when `names` is empty) with Paired Devices ▸ name ▸
    /// Revoke…, then the confirmation. Returns who was revoked.
    static func revoke(_ names: [String]) throws -> [String] {
        var done: [String] = []
        for _ in 0..<20 {
            let menu = try openMenu()
            guard let devices = menuItem(menu, "Paired Devices"), let list = submenu(devices) else { break }
            let rows = AX.children(list).filter { AX.role($0) == kAXMenuItemRole }
            guard let row = rows.first(where: { r in
                guard let n = AX.string(r, kAXTitleAttribute), !n.isEmpty else { return false }
                return names.isEmpty || names.contains(n)
            }), let name = AX.string(row, kAXTitleAttribute) else { break }
            guard let actions = submenu(row), let revoke = menuItem(actions, "Revoke…") else {
                closeMenu(); throw AgentError("no Revoke… item for \(name)")
            }
            AX.press(revoke)
            closeMenu()
            // Confirm in the alert, like a person would.
            guard let app = running, let confirm = AX.wait(5, { () -> AXUIElement? in
                for w in AX.windows(AX.app(app.processIdentifier)) {
                    if let b = AX.button(in: w, labeled: "Revoke") { return b }
                }
                return nil
            }) else { throw AgentError("no Revoke confirmation for \(name)") }
            AX.press(confirm)
            done.append(name)
            // A pressed item deep in a submenu can leave the menu open on its old contents;
            // close it so the next pass reads a freshly built one.
            closeMenu()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        closeMenu()
        return done
    }

    /// The menu's item titles (status line first), then closes it.
    static func menuTexts() throws -> [String] {
        let t = menuTitles(try openMenu())
        closeMenu()
        return t
    }

    private static func isPaused(_ texts: [String]) -> Bool {
        texts.contains("Sharing Paused") || texts.contains("Sharing Stopped")
    }

    /// Turns remote control back on if the host is paused (the emergency shortcut
    /// pauses it). Returns the menu texts seen before.
    static func unpause() throws -> [String] {
        try setPaused(false)
    }

    /// Pauses or resumes sharing (the menu's Pause Sharing / Resume Sharing item). Returns
    /// the menu texts seen before.
    static func setPaused(_ on: Bool) throws -> [String] {
        let menu = try openMenu()
        let t = menuTitles(menu)
        if isPaused(t) != on {
            let title = on ? "Pause Sharing" : "Resume Sharing"
            guard let item = menuItem(menu, title) else { closeMenu(); throw AgentError("no \(title) item") }
            AX.press(item)   // choosing an item closes the menu
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        closeMenu()
        return t
    }

    static func setDefault(_ d: DefaultValue) {
        let v: CFPropertyList? = d.bool.map { $0 as CFBoolean } ?? d.string.map { $0 as CFString }
        CFPreferencesSetAppValue(d.key as CFString, v, bundleID as CFString)
        CFPreferencesAppSynchronize(bundleID as CFString)
    }
}

/// System and first-login prompts that would otherwise block a run.
enum Prompts {
    /// Presses Allow on prompts that name Farhand (local network, screen capture
    /// reconfirmation, folder access), and steps through Setup Assistant's Apple Account
    /// screens. Returns a line per button pressed.
    static func allow() -> [String] {
        var pressed: [String] = []
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != me
            && app.bundleIdentifier != FarhandUI.bundleID {
            let ax = AX.app(app.processIdentifier)
            for w in AX.windows(ax) {
                let text = AX.texts(w).joined(separator: " ")
                if text.contains("Farhand"), let allow = AX.button(in: w, labeled: "Allow") {
                    AX.press(allow)
                    pressed.append("\(app.localizedName ?? "?"): Allow (\(text.prefix(80)))")
                }
            }
        }
        if let setup = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.SetupAssistant" }) {
            let ax = AX.app(setup.processIdentifier)
            for _ in 0..<8 {
                guard let w = AX.windows(ax).first else { break }
                let order = ["Set Up Later", "Skip", "Not Now", "Don't Use", "Get Started", "Continue"]
                guard let b = order.lazy.compactMap({ AX.button(in: w, labeled: $0) }).first else { break }
                pressed.append("Setup Assistant: \(AX.labels(b).first ?? "?")")
                AX.press(b)
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
        }
        return pressed
    }
}

enum ForceQuit {
    static func window() -> AXUIElement? {
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.apple.loginwindow" {
            if let w = AX.windows(AX.app(app.processIdentifier)).first(where: { AX.string($0, kAXTitleAttribute) == "Force Quit Applications" }) {
                return w
            }
        }
        return nil
    }

    static func close() {
        guard let w = window(), let b = AX.element(w, kAXCloseButtonAttribute) else { return }
        AX.press(b)
    }
}

enum Mouse {
    /// Moves the pointer to a global top-left point (opens a submenu under it).
    static func move(_ p: CGPoint) {
        CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved,
                mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(150_000)
    }

    /// A left click at a global top-left point.
    static func click(_ p: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        // Explicitly no modifiers: a ⌘-click on a menu bar item drags it instead of opening it.
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
            e?.flags = []
            e?.post(tap: .cghidEventTap)
            usleep(type == .mouseMoved ? 50_000 : 40_000)
        }
    }
}

enum Keyboard {
    /// Types text as Unicode keyboard events (layout independent).
    static func type(_ s: String) {
        let src = CGEventSource(stateID: .hidSystemState)
        for ch in s.utf16 {
            var c = ch
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
                e?.post(tap: .cghidEventTap)
                usleep(8_000)
            }
        }
    }

    /// Presses or releases ⌥ on its own (menus show their alternate items while it's down).
    static func option(_ down: Bool) {
        let src = CGEventSource(stateID: .hidSystemState)
        let e = CGEvent(keyboardEventSource: src, virtualKey: 0x3A, keyDown: down) // kVK_Option
        e?.flags = down ? .maskAlternate : []
        e?.post(tap: .cghidEventTap)
    }

    /// ⌃⌘Q: Lock Screen.
    static func lockScreen() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0x0C, keyDown: down) // kVK_ANSI_Q
            e?.flags = [.maskControl, .maskCommand]
            e?.post(tap: .cghidEventTap)
            usleep(8_000)
        }
    }

    static func escape() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            CGEvent(keyboardEventSource: src, virtualKey: 0x35, keyDown: down)?.post(tap: .cghidEventTap) // kVK_Escape
            usleep(8_000)
        }
    }

    static func backspace(_ n: Int) {
        let src = CGEventSource(stateID: .hidSystemState)
        for _ in 0..<n {
            for down in [true, false] {
                CGEvent(keyboardEventSource: src, virtualKey: 0x33, keyDown: down)?.post(tap: .cghidEventTap) // kVK_Delete
                usleep(8_000)
            }
        }
    }

    /// ⌃⌥⌘. (Farhand's emergency end-session shortcut).
    static func endSessionHotkey() {
        let src = CGEventSource(stateID: .hidSystemState)
        let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0x2F, keyDown: down) // kVK_ANSI_Period
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
            usleep(30_000)
        }
        releaseModifiers()
    }

    /// Key-ups for ⌃⌥⌘⇧ so no modifier state lingers after a shortcut.
    static func releaseModifiers() {
        let src = CGEventSource(stateID: .hidSystemState)
        for key: CGKeyCode in [0x3B, 0x3A, 0x37, 0x38] { // kVK_Control, Option, Command, Shift
            let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false)
            e?.type = .flagsChanged
            e?.flags = []
            e?.post(tap: .cghidEventTap)
            usleep(10_000)
        }
    }
}
