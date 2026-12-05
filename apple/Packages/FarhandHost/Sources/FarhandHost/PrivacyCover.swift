import AppKit
import os

/// The title of the privacy screen's windows. `ScreenCaptureMedia` leaves windows with it
/// out of the stream, so the device in control sees the real screen while the person at
/// the Mac sees the cover.
public enum PrivacyScreenWindow {
    public static let title = "Farhand privacy screen"
}

/// The privacy screen: a cover over every display of this Mac while a device controls it,
/// so people near the Mac can't watch the session.
///
/// - **Frosted:** the screen blurred and darkened. Movement shows, nothing can be read.
/// - **Opaque:** solid dark. Nothing of the session shows.
///
/// The cover always says which device is in control and how to stop it. It sits above
/// the menu bar and the Dock, and it never takes clicks: the device's injected clicks go
/// through it to the windows underneath. When the emergency shortcut is unavailable the
/// menu bar stays uncovered, so the owner can still end the session from Farhand's menu.
/// macOS shows the lock screen, password prompts and some system alerts above it.
@MainActor
public final class PrivacyCover {
    public enum Style: Equatable, Sendable {
        case frosted, opaque
    }

    public private(set) var style: Style?
    private(set) var panels: [NSPanel] = []
    private var content: (deviceName: String, stopHint: String, coversMenuBar: Bool)?
    private var screenObserver: NSObjectProtocol?

    /// The tint over the blur in Frosted, and the colour of Opaque.
    static let frostedTint = NSColor(white: 0.04, alpha: 0.42)
    static let opaqueColor = NSColor(red: 0.055, green: 0.06, blue: 0.075, alpha: 1)

    public init() {}

    /// Above everything an app can draw over, menu bar and Dock included.
    static let coverLevel = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
    /// Just under the menu bar, which then stays usable.
    static let underMenuBarLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)

    /// Covers every display (again, if already shown: a new style or text replaces the old).
    /// `stopHint` is the line that says how to end the session.
    public func show(_ style: Style, deviceName: String, stopHint: String, coversMenuBar: Bool) {
        self.style = style
        content = (deviceName, stopHint, coversMenuBar)
        rebuild()
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.style != nil { self?.rebuild() } }
            }
        }
    }

    public func hide() {
        style = nil
        content = nil
        for p in panels { p.orderOut(nil) }
        panels.removeAll()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    /// One panel per display, fitted to it. Panels are reused while the display count holds.
    private func rebuild() {
        guard let style, let content else { return }
        let screens = NSScreen.screens
        while panels.count > screens.count { panels.removeLast().orderOut(nil) }
        while panels.count < screens.count { panels.append(Self.makePanel()) }
        for (panel, screen) in zip(panels, screens) {
            panel.level = content.coversMenuBar ? Self.coverLevel : Self.underMenuBarLevel
            panel.setFrame(screen.frame, display: false)
            panel.contentView = Self.makeContent(style, frame: NSRect(origin: .zero, size: screen.frame.size),
                                                 deviceName: content.deviceName, stopHint: content.stopHint)
            panel.orderFrontRegardless()
        }
    }

    static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = PrivacyScreenWindow.title          // kept out of the stream by this title
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true                   // injected clicks reach the apps below
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.canHide = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return p
    }

    private static func makeContent(_ style: Style, frame: NSRect, deviceName: String, stopHint: String) -> NSView {
        let root = NSView(frame: frame)
        root.autoresizingMask = [.width, .height]
        switch style {
        case .frosted:
            let blur = NSVisualEffectView(frame: frame)
            blur.material = .fullScreenUI
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.autoresizingMask = [.width, .height]
            root.addSubview(blur)
            let tint = NSView(frame: frame)
            tint.wantsLayer = true
            tint.layer?.backgroundColor = frostedTint.cgColor
            tint.autoresizingMask = [.width, .height]
            root.addSubview(tint)
        case .opaque:
            root.wantsLayer = true
            root.layer?.backgroundColor = opaqueColor.cgColor
        }

        let symbol = NSImageView(image: NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil) ?? NSImage())
        symbol.symbolConfiguration = .init(pointSize: 44, weight: .light)
        symbol.contentTintColor = NSColor(white: 1, alpha: 0.85)
        let title = label("This Mac is being used remotely", size: 26, weight: .semibold, alpha: 0.95)
        let who = label("\(deviceName) is in control.", size: 15, weight: .regular, alpha: 0.75)
        let hint = label(stopHint, size: 13, weight: .medium, alpha: 0.6)
        let stack = NSStackView(views: [symbol, title, who, hint])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(18, after: symbol)
        stack.setCustomSpacing(22, after: who)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -80),
        ])
        return root
    }

    private static func label(_ text: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = NSColor(white: 1, alpha: alpha)
        l.alignment = .center
        l.lineBreakMode = .byWordWrapping
        l.maximumNumberOfLines = 3
        return l
    }
}
