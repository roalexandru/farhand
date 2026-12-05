import AppKit
import FarhandClient
import FarhandHost
import SwiftUI

/// Amber pill at the top of the screen while this Mac is being controlled.
/// It's left out of the capture (Farhand's own windows are excluded).
///
/// Clicking it slides it up into the menu bar item, which stays amber with the device
/// name for the whole session. HostController brings it back when something
/// changes (a new session, another device, a terminal opening). Clicks injected for the
/// device in control don't count (`InjectedInput`).
@MainActor
final class ControlledOverlay {
    private var panel: NSPanel?
    private var pill: ClickableHostingView<ControlledPill>?
    /// The pill is tucked away (collapsed into the menu bar), not just absent.
    private(set) var collapsed = false
    /// Called when the person clicks the pill.
    var onClick: (() -> Void)?

    private static let collapseDuration: TimeInterval = 0.35
    private static let expandDuration: TimeInterval = 0.3

    /// `hotkeyAvailable` is false when the emergency shortcut failed to register (F-11);
    /// the pill then points at the menu bar instead of advertising a dead shortcut.
    /// `terminal`: a shell from that device is open on this Mac (Terminal).
    /// `visible`: false updates the content but leaves a collapsed pill where it is.
    ///
    /// Layout: the SwiftUI pill sits at a fixed size inside a plain container view, and its
    /// hosting view doesn't size the window (`sizingOptions = []`). The panel's frame is
    /// only ever set to the pill's size; the collapse and expand animations move and fade it
    /// instead of shrinking it. Shrinking a panel whose hosting view drives the window size
    /// made AppKit loop on update-constraints passes and crash (0.1.3, 0.1.4).
    func show(deviceName: String, terminal: Bool = false, hotkeyAvailable: Bool, visible: Bool = true) {
        let content = ControlledPill(deviceName: deviceName, terminal: terminal, hotkeyAvailable: hotkeyAvailable)
        let view: ClickableHostingView<ControlledPill>
        if let pill {
            pill.rootView = content
            view = pill
        } else {
            view = ClickableHostingView(rootView: content)
            view.sizingOptions = []
            view.translatesAutoresizingMaskIntoConstraints = true
            view.autoresizingMask = []
            view.onClick = { [weak self] in self?.onClick?() }
            pill = view
        }
        let size = view.fittingSize
        view.frame = NSRect(origin: .zero, size: size)

        let p = panel ?? makePanel()
        if view.superview == nil { p.contentView?.addSubview(view) }
        panel = p
        guard visible else {
            // Keep the panel sized for the new content, wherever it is now.
            if p.frame.size != size { p.setFrame(NSRect(origin: p.frame.origin, size: size), display: false) }
            return
        }

        let target = restingFrame(for: size)
        if collapsed {
            // Come back out of the menu bar item: the reverse of the collapse.
            collapsed = false
            p.setFrame(tuckedFrame(for: target), display: false)
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Self.expandDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                p.animator().setFrame(target, display: true)
                p.animator().alphaValue = 1
            }
        } else {
            p.alphaValue = 1
            p.setFrame(target, display: true)
            p.orderFrontRegardless()
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let container = NSView(frame: .zero)
        container.autoresizesSubviews = false
        p.contentView = container
        p.title = "Farhand session indicator"   // kept out of the stream by this title
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.ignoresMouseEvents = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return p
    }

    /// Slides the pill up into the menu bar item and fades it out.
    func collapse() {
        guard let p = panel, p.isVisible, !collapsed else { return }
        collapsed = true
        let end = tuckedFrame(for: p.frame)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.collapseDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().setFrame(end, display: true)
            p.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A show() during the animation wins.
                guard let self, self.collapsed else { return }
                p.orderOut(nil)
            }
        }
    }

    /// Session over: gone, and the next session starts with the full pill.
    func hide() {
        collapsed = false
        panel?.orderOut(nil)
        panel?.alphaValue = 1
    }

    // MARK: geometry

    private func restingFrame(for size: NSSize) -> NSRect {
        guard let screen = NSScreen.main else { return NSRect(origin: .zero, size: size) }
        let f = screen.visibleFrame
        return NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height - 8, width: size.width, height: size.height)
    }

    /// `frame` moved (same size) so it's centred on Farhand's menu bar item, or on the top
    /// edge of the screen above it if the item can't be found (hidden by a menu bar manager,
    /// pushed off by the notch). Same size on purpose: see show().
    private func tuckedFrame(for frame: NSRect) -> NSRect {
        let centre: NSPoint
        if let item = Self.statusItemFrame(), item.width > 0 {
            centre = NSPoint(x: item.midX, y: item.midY)
        } else {
            centre = NSPoint(x: frame.midX, y: NSScreen.main?.frame.maxY ?? frame.maxY)
        }
        return NSRect(x: centre.x - frame.width / 2, y: centre.y - frame.height / 2, width: frame.width, height: frame.height)
    }

    /// Frame of the MenuBarExtra's status item window (AppKit doesn't expose the
    /// SwiftUI status item directly).
    private static func statusItemFrame() -> NSRect? {
        NSApp.windows.first { String(describing: type(of: $0)).contains("NSStatusBarWindow") && $0.isVisible }?.frame
    }
}

/// Takes the click itself (also when Farhand isn't active) instead of passing it to SwiftUI.
private final class ClickableHostingView<Content: View>: NSHostingView<Content> {
    var onClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    /// Only a click made at this Mac puts the pill away: the device in control must not
    /// be able to hide the sign that it is in control (S2).
    override func mouseDown(with event: NSEvent) {
        guard !InjectedInput.isInjected(event) else { return }
        onClick?()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

struct ControlledPill: View {
    let deviceName: String
    var terminal = false
    let hotkeyAvailable: Bool
    var body: some View {
        HStack(spacing: 8) {
            if terminal {
                Image(systemName: "terminal.fill").font(.system(size: 10, weight: .bold))
            } else {
                Circle().fill(Theme.ink).frame(width: 7, height: 7)
            }
            Text(terminal ? "Terminal open from \(deviceName)" : "Controlled from \(deviceName)")
                .font(.system(size: 12, weight: .semibold))
            // The hotkey ends the session and pauses hosting, hence "stop" rather than "end".
            Text(hotkeyAvailable ? "· \(GlobalHotkey.displayString) to stop" : "· End from the menu bar")
                .font(.system(size: 12)).opacity(0.75)
            // Says the pill can be put away (into the menu bar, above it).
            Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold)).opacity(0.6)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Theme.controlled, in: Capsule())
        .padding(4)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Click to hide it in the menu bar. It comes back if anything changes.")
    }
}

#if DEBUG
/// Debug builds: `-FarhandOverlayDemo` cycles the pill (show, collapse, show again, switch to
/// terminal, collapse) without a session, then exits 0. Reproduces layout problems such as
/// the update-constraints loop that crashed 0.1.3 and 0.1.4 when the pill was hidden.
@MainActor
enum ControlledOverlayDemo {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-FarhandOverlayDemo") }
    private static let overlay = ControlledOverlay()

    static func run(cycles: Int = 6) {
        var steps: [() -> Void] = []
        for i in 0..<cycles {
            steps.append { overlay.show(deviceName: "Demo iPhone", terminal: i % 2 == 1, hotkeyAvailable: true) }
            steps.append { overlay.collapse() }
            steps.append { overlay.show(deviceName: "Demo iPhone", terminal: i % 2 == 1, hotkeyAvailable: true, visible: false) }
            steps.append { overlay.show(deviceName: "Demo iPhone \(i)", terminal: i % 2 == 0, hotkeyAvailable: i % 3 != 0) }
        }
        steps.append { overlay.hide() }
        steps.append { print("OVERLAY DEMO OK"); exit(0) }
        for (n, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + Double(n) * 0.45) { step() }
        }
    }
}
#endif
