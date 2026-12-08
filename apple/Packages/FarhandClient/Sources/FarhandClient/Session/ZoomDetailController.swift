import CoreGraphics
import FarhandCore
import Foundation

/// Zoom detail for one session (README §6): asks the host for the area around what is
/// shown when that brings more detail (`ZoomDetail.decide`), tells the renderer which
/// areas the host streams, and gives up for the session if an area never shows.
@MainActor
final class ZoomDetailController {
    /// How long an area may take to show before zoom detail turns off for the session.
    static let firstFrameTimeout: Duration = .seconds(2)
    /// A new picture size (zoom changed) is asked for once the zoom rests this long.
    static let settle: Duration = .milliseconds(250)
    /// A moved area (pan) at most this often.
    static let panInterval: TimeInterval = 0.12

    private let send: (FHChannelMessage) -> Void
    private let renderer: FarhandVideoView
    /// The host offers zoom detail (HostFeatures.viewport).
    var available = false {
        didSet {
            if !available { stop() }
            syncRenderer()
        }
    }
    /// Off for this session: the host refused, or an area never showed.
    private(set) var refused = false
    /// The area asked for last, nil for the whole display.
    private(set) var asked: (generation: UInt8, area: ZoomDetail.Area)? { didSet { syncRenderer() } }
    /// The area of the latest frame drawn.
    private(set) var shown: UInt8?
    private var generation: UInt8 = 0
    private var latest: (viewport: Viewport, native: CGSize)?
    private var lastAsk = Date.distantPast
    private var pending: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    /// Telemetry: the first area that showed, and a fallback (once each per session).
    var onFirstShown: (() -> Void)?
    var onFallback: (() -> Void)?

    init(renderer: FarhandVideoView, send: @escaping (FHChannelMessage) -> Void) {
        self.renderer = renderer
        self.send = send
    }

    private func syncRenderer() {
        renderer.setZoomDetail(offered: available, expectingArea: asked != nil)
    }

    /// Without an answer (ViewportApplied) at all, zoom detail gives up after this long.
    static let answerTimeout: Duration = .seconds(5)

    /// A new session: whole display, nothing asked, may try again.
    func reset() {
        pending?.cancel(); deadline?.cancel()
        refused = false
        asked = nil
        shown = nil
        latest = nil
        renderer.clearAreas()
    }

    /// The viewport or the display changed.
    func update(_ viewport: Viewport, native: CGSize) {
        latest = (viewport, native)
        guard available, !refused else { return }
        switch ZoomDetail.decide(viewport, native: native, current: asked?.area) {
        case .keep:
            pending?.cancel()
        case .whole:
            pending?.cancel()
            if asked != nil { whole() }
        case .ask(let area):
            let resized = asked.map { $0.area.width != area.width || $0.area.height != area.height } ?? true
            let wait: Duration
            if resized {
                wait = Self.settle
            } else {
                let since = Date().timeIntervalSince(lastAsk)
                guard since < Self.panInterval else { pending?.cancel(); return ask(area) }
                wait = .milliseconds(Int((Self.panInterval - since) * 1000) + 1)
            }
            pending?.cancel()
            pending = Task { @MainActor [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self, let l = self.latest, self.available, !self.refused else { return }
                if case .ask(let a) = ZoomDetail.decide(l.viewport, native: l.native, current: self.asked?.area) { self.ask(a) }
            }
        }
    }

    private func ask(_ area: ZoomDetail.Area) {
        generation = generation == 255 ? 1 : generation + 1
        let g = generation
        renderer.removeArea(g)
        asked = (g, area)
        lastAsk = Date()
        send(Channel.viewport(generation: g, rect: area.rect, size: (area.width, area.height)))
        startDeadline(g, Self.answerTimeout)
    }

    /// Gives up if area `g` hasn't shown by then.
    private func startDeadline(_ g: UInt8, _ after: Duration) {
        deadline?.cancel()
        deadline = Task { @MainActor [weak self] in
            try? await Task.sleep(for: after)
            guard !Task.isCancelled, let self, self.asked?.generation == g, self.shown != g else { return }
            self.fail()
        }
    }

    private func whole() {
        asked = nil
        deadline?.cancel()
        send(Channel.wholeDisplay)
    }

    private func stop() {
        pending?.cancel()
        if asked != nil { whole() }
    }

    /// An area never showed: the whole display for the rest of the session.
    private func fail() {
        refused = true
        pending?.cancel()
        whole()
        onFallback?()
    }

    /// The host's ViewportApplied.
    func applied(_ a: FHViewportApplied) {
        guard a.generation != 0 else {
            if a.refused {
                let wasOn = !refused
                refused = true
                pending?.cancel(); deadline?.cancel()
                asked = nil
                if wasOn { onFallback?() }
            } else if asked != nil {
                // The host went back to the whole display by itself (capture restarted).
                // Frames of the area may still be on their way: the areas stay known
                // until a whole frame is drawn (`wholeDrawn`).
                hostWentWhole()
            }
            return
        }
        guard a.generation <= 255,
              ViewportGeometry.isValidArea(x: a.x, y: a.y, width: a.width, height: a.height),
              (64...8192).contains(a.widthPx), (16...8192).contains(a.heightPx) else { return }
        let area = ZoomDetail.Area(rect: CGRect(x: CGFloat(a.x), y: CGFloat(a.y), width: CGFloat(a.width), height: CGFloat(a.height)),
                                   width: Int(a.widthPx), height: Int(a.heightPx))
        let g = UInt8(a.generation)
        renderer.setArea(area, generation: g)
        // Compare later views with what the host really streams; its frames are due now.
        if asked?.generation == g, shown != g {
            asked = (g, area)
            startDeadline(g, Self.firstFrameTimeout)
        } else if asked?.generation == g {
            asked = (g, area)
        }
    }

    /// A frame of area `generation` was drawn.
    func areaDrawn(_ generation: UInt8) {
        if shown == nil { onFirstShown?() }
        shown = generation
        if asked?.generation == generation { deadline?.cancel() }
    }

    /// A whole-display frame was drawn: once nothing is asked, the old areas can go.
    func wholeDrawn() {
        // While an area shows, the host sends only that area's frames: a whole one means
        // it started over (a new connection) without a ViewportApplied.
        if let a = asked, shown == a.generation {
            hostWentWhole()
            shown = nil
            renderer.clearAreas()
            return
        }
        guard asked == nil, shown != nil else { return }
        shown = nil
        renderer.clearAreas()
    }

    /// The host streams the whole display again on its own: ask anew once things settle.
    private func hostWentWhole() {
        asked = nil
        deadline?.cancel()
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, let l = self.latest else { return }
            self.update(l.viewport, native: l.native)
        }
    }
}
