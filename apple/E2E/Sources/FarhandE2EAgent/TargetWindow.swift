import AppKit
import E2EProtocol

/// A window covering the main screen below the menu bar. The top half records clicks and
/// scrolls in global top-left coordinates; the bottom half is a text view for typing.
final class TargetWindow: NSWindow {
    private(set) var clicks: [Click] = []
    private(set) var scrollY: Double = 0
    let textView = NSTextView()
    private let pad = ClickPad()

    init() {
        let screen = NSScreen.main!.visibleFrame
        super.init(contentRect: screen, styleMask: [.titled], backing: .buffered, defer: false)
        title = "Farhand E2E target"
        // A LaunchAgent can't activate itself (macOS ignores activate() from the background),
        // so float above normal windows; a click from the client then makes it key.
        level = .floating
        isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(origin: .zero, size: screen.size))
        let half = screen.height / 2
        pad.frame = NSRect(x: 0, y: half, width: screen.width, height: screen.height - half)
        pad.autoresizingMask = [.width, .minYMargin]
        pad.onClick = { [weak self] p, b, n in self?.record(p, b, n) }
        pad.onScroll = { [weak self] dy in self?.scrollY += dy }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: screen.width, height: half))
        scroll.autoresizingMask = [.width, .height]
        textView.frame = scroll.bounds
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 24, weight: .regular)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        scroll.documentView = textView
        content.addSubview(pad)
        content.addSubview(scroll)
        contentView = content
    }

    private func record(_ windowPoint: NSPoint, _ button: Int, _ count: Int) {
        let g = convertPoint(toScreen: windowPoint)
        let top = NSScreen.screens[0].frame.maxY
        clicks.append(Click(x: Double(g.x), y: Double(top - g.y), button: button, count: count))
    }

    func reset() {
        clicks = []
        scrollY = 0
        textView.string = ""
    }

    /// Global top-left rect of a view.
    func globalRect(_ v: NSView) -> Rect {
        let r = convertToScreen(v.convert(v.bounds, to: nil))
        let top = NSScreen.screens[0].frame.maxY
        return Rect(x: Double(r.minX), y: Double(top - r.maxY), w: Double(r.width), h: Double(r.height))
    }

    var state: TargetState {
        TargetState(pad: globalRect(pad), textArea: globalRect(textView.enclosingScrollView ?? textView),
                    text: textView.string, clicks: clicks, scrollY: scrollY, isKeyWindow: isKeyWindow)
    }
}

final class ClickPad: NSView {
    var onClick: ((NSPoint, Int, Int) -> Void)?
    var onScroll: ((Double) -> Void)?
    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.1, green: 0.35, blue: 0.4, alpha: 1).setFill()
        bounds.fill()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { onClick?(e.locationInWindow, 0, e.clickCount) }
    override func rightMouseDown(with e: NSEvent) { onClick?(e.locationInWindow, 1, e.clickCount) }
    override func scrollWheel(with e: NSEvent) { onScroll?(Double(e.scrollingDeltaY)) }
}
