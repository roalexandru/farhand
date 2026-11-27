import AppKit
import FarhandClient
import FarhandHost
import SwiftUI

/// Amber pill at the top of the screen while this Mac is being controlled.
/// It's left out of the capture (Farhand's own windows are excluded).
///
/// Clicking it tucks it into the menu bar item, which stays amber with the device
/// name for the whole session. HostController brings it back when something
/// changes (a new session, another device, a terminal opening).
@MainActor
final class ControlledOverlay {
    private var panel: NSPanel?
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
    func show(deviceName: String, terminal: Bool = false, hotkeyAvailable: Bool, visible: Bool = true) {
        let view = ClickableHostingView(rootView: ControlledPill(deviceName: deviceName, terminal: terminal, hotkeyAvailable: hotkeyAvailable))
        view.onClick = { [weak self] in self?.onClick?() }
        view.frame.size = view.fittingSize
        let p = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = view
        p.title = "Farhand session indicator"   // kept out of the stream by this title
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.ignoresMouseEvents = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel = p
        guard visible else { return }

        let target = restingFrame(for: view.fittingSize)
        if collapsed {
            // Come back out of the menu bar item: the reverse of the collapse.
            collapsed = false
            p.setFrame(menuBarFrame(near: target), display: false)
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

    /// Shrinks the pill into the menu bar item and hides it.
    func collapse() {
        guard let p = panel, p.isVisible, !collapsed else { return }
        collapsed = true
        let end = menuBarFrame(near: p.frame)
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

    /// A small rect centred on Farhand's menu bar item, or on the top edge of the
    /// screen above `frame` if the item can't be found (hidden by a menu bar manager,
    /// pushed off by the notch).
    private func menuBarFrame(near frame: NSRect) -> NSRect {
        let size = NSSize(width: 24, height: 12)
        if let item = Self.statusItemFrame(), item.width > 0 {
            return NSRect(x: item.midX - size.width / 2, y: item.midY - size.height / 2, width: size.width, height: size.height)
        }
        let top = (NSScreen.main?.frame.maxY ?? frame.maxY)
        return NSRect(x: frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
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
    override func mouseDown(with event: NSEvent) { onClick?() }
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
                Circle().fill(Theme.background).frame(width: 7, height: 7)
            }
            Text(terminal ? "Terminal open from \(deviceName)" : "Controlled from \(deviceName)")
                .font(.system(size: 12, weight: .semibold))
            // The hotkey ends the session and pauses hosting, hence "stop" rather than "end".
            Text(hotkeyAvailable ? "· \(GlobalHotkey.displayString) to stop" : "· End from the menu bar")
                .font(.system(size: 12)).opacity(0.75)
            // Says the pill can be put away (into the menu bar, above it).
            Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold)).opacity(0.6)
        }
        .foregroundStyle(Theme.background)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Theme.controlled, in: Capsule())
        .padding(4)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Click to hide it in the menu bar. It comes back if anything changes.")
    }
}
