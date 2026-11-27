import AppKit
import FarhandClient
import FarhandHost
import SwiftUI

/// Amber pill at the top of the screen while this Mac is being controlled.
/// It ignores the mouse and is left out of the capture (Farhand's own windows are excluded).
@MainActor
final class ControlledOverlay {
    private var panel: NSPanel?

    func show(deviceName: String) {
        let view = NSHostingView(rootView: ControlledPill(deviceName: deviceName))
        view.frame.size = view.fittingSize
        let p = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = view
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
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.background).frame(width: 7, height: 7)
            Text("Controlled from \(deviceName)").font(.system(size: 12, weight: .semibold))
            Text("· \(GlobalHotkey.displayString) to end").font(.system(size: 12)).opacity(0.75)
        }
        .foregroundStyle(Theme.background)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Theme.controlled, in: Capsule())
        .padding(4)
    }
}
