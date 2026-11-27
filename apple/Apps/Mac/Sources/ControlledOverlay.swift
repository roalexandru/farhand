import AppKit
import FarhandClient
import FarhandHost
import SwiftUI

/// Amber pill at the top of the screen while this Mac is being controlled.
/// It ignores the mouse and is left out of the capture (Farhand's own windows are excluded).
@MainActor
final class ControlledOverlay {
    private var panel: NSPanel?

    /// `hotkeyAvailable` is false when the emergency shortcut failed to register (F-11);
    /// the pill then points at the menu bar instead of advertising a dead shortcut.
    /// `terminal`: a shell from that device is open on this Mac (Terminal).
    func show(deviceName: String, terminal: Bool = false, hotkeyAvailable: Bool) {
        let view = NSHostingView(rootView: ControlledPill(deviceName: deviceName, terminal: terminal, hotkeyAvailable: hotkeyAvailable))
        view.frame.size = view.fittingSize
        let p = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = view
        p.title = "Farhand session indicator"   // kept out of the stream by this title
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        if let screen = NSScreen.main {
            let size = view.fittingSize
            let f = screen.visibleFrame
            p.setFrame(NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height - 8, width: size.width, height: size.height), display: true)
        }
        p.orderFrontRegardless()
        panel = p
    }

    func hide() { panel?.orderOut(nil) }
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
        }
        .foregroundStyle(Theme.background)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Theme.controlled, in: Capsule())
        .padding(4)
    }
}
