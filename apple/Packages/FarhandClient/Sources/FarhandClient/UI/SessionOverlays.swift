import FarhandCore
import SwiftUI

/// Placeholder that shows the last screenshot of the host, blurred while
/// connecting, and sharpens away when the first live frame arrives.
///
/// The overlays in this file sit on the remote screen in both apps, so each forces the
/// dark appearance at its root whatever the system appearance is.
public struct ConnectingOverlay: View {
    @ObservedObject var model: RemoteSessionModel
    public init(model: RemoteSessionModel) { self.model = model }

    private var message: String? {
        switch model.display {
        case .connecting(let s): s
        case .reconnecting: "Reconnecting…"
        case .ended(let s), .failed(let s): s
        case .live: model.hasLiveFrame ? nil : "Waiting for video…"
        }
    }

    private var showPlaceholder: Bool { !model.hasLiveFrame }
    private var isError: Bool { if case .failed = model.display { true } else { false } }

    public var body: some View {
        ZStack {
            if let img = model.placeholder {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .blur(radius: showPlaceholder ? 18 : 0)
                    .opacity(showPlaceholder ? 1 : 0)
                    .animation(.easeOut(duration: 0.35), value: showPlaceholder)
                    .allowsHitTesting(false)
            }
            if let message {
                VStack(spacing: 12) {
                    if !isError, model.display != .live || !model.hasLiveFrame {
                        if case .ended = model.display {} else { ProgressView().tint(Theme.accent) }
                    }
                    Text(message)
                        .font(Theme.body(14))
                        .foregroundStyle(isError ? Theme.danger : Theme.textPrimary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                .environment(\.colorScheme, .dark)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: message)
    }
}

/// Small pill saying how the media travels: "Direct · IPv6", "Direct", "Relayed"
/// (the fallback order). Nothing on the local network or before the path is known.
public struct PathBadge: View {
    let route: SessionStats.Route
    public init(route: SessionStats.Route) { self.route = route }

    public static func isShown(_ route: SessionStats.Route) -> Bool { route != .unknown && route != .lan }

    public var body: some View {
        if Self.isShown(route) {
            Label(route.label, systemImage: route == .relay ? "arrow.triangle.swap" : "arrow.left.and.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Theme.surfaceRaised.opacity(0.9), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.stroke))
                // Drawn over the remote screen (or a dark toolbar): always the dark look.
                .environment(\.colorScheme, .dark)
                .accessibilityIdentifier(route == .relay ? "relayed-badge" : "path-badge")
        }
    }
}

/// Debug numbers (latency, fps, path) for verifying the acceptance checks.
public struct StatsHUD: View {
    @ObservedObject var model: RemoteSessionModel
    public init(model: RemoteSessionModel) { self.model = model }

    public var body: some View {
        let s = model.stats
        VStack(alignment: .leading, spacing: 2) {
            row("path", "\(s.route.rawValue) \(s.localCandidateType)/\(s.remoteCandidateType) \(s.networkType)")
            row("video", "\(s.width ?? 0)×\(s.height ?? 0) @ \(fmt(s.fps)) fps \(s.codec.replacingOccurrences(of: "video/", with: ""))")
            row("rtt", "\(fmt(s.rttMs)) ms  est \(fmt(s.estimatedLatencyMs)) ms")
            row("decode", "\(fmt(s.avgDecodeMs)) ms  jitter \(fmt(s.jitterBufferMs)) ms")
            row("frames", "\(s.framesDecoded) dropped \(s.framesDropped)")
            row("first", "\(fmt(model.firstFrameMs)) ms  recover \(fmt(model.lastRecoveryMs)) ms")
        }
        .font(Theme.mono(10))
        .foregroundStyle(Theme.textPrimary)
        .padding(8)
        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) { Text(k).foregroundStyle(Theme.accent).frame(width: 44, alignment: .leading); Text(v) }
    }

    private func fmt(_ d: Double?) -> String { d.map { String(format: "%.0f", $0) } ?? "–" }
}

/// File and clipboard transfer status: progress with Cancel while running, the result after.
public struct TransferPill: View {
    @ObservedObject var model: RemoteSessionModel
    public init(model: RemoteSessionModel) { self.model = model }

    public var body: some View {
        if let s = model.transferStatus {
            HStack(spacing: 10) {
                Image(systemName: s.isError ? "exclamationmark.triangle.fill" : s.fraction == nil ? "checkmark.circle.fill" : "arrow.up.arrow.down.circle")
                    .foregroundStyle(s.isError ? Theme.danger : Theme.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.text).font(Theme.body(13)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                    if let f = s.fraction { ProgressView(value: f).tint(Theme.accent).frame(maxWidth: 220) }
                }
                Button {
                    if s.canCancel { model.cancelTransfers() } else { model.dismissTransferStatus() }
                } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.canCancel ? "Cancel transfer" : "Dismiss")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .environment(\.colorScheme, .dark)
            .transition(.opacity)
        }
    }
}

/// The Resolution choices for a session menu: the Mac's own (default), the mode that
/// fits this screen or window, or one of the display's modes.
/// The resolution choices for a menu. Built from a snapshot of the model, not by observing
/// it: the model publishes stats every second, and a menu whose content is rebuilt while
/// it's open redraws, jumps and flickers (seen on iPhone, 2026-11-29). Compare with
/// `.equatable()` so it only changes when the choices do.
public struct ResolutionPicker: View, Equatable {
    let selection: ResolutionChoice
    let modes: [FHDisplayMode]
    let fitMode: FHDisplayMode?
    let fitTitle: String
    private let select: (ResolutionChoice) -> Void

    /// `includeLowResolution: false` leaves out the non-HiDPI modes when HiDPI ones exist
    /// (blurry, and on a 5K Mac they make the list long enough to scroll). A display with
    /// only low-resolution modes keeps them all, and the current choice always stays.
    public init(model: RemoteSessionModel, fitTitle: String, includeLowResolution: Bool = true) {
        selection = model.resolution
        let current = model.resolution, all = model.resolutionModes
        let dropLow = !includeLowResolution && all.contains(where: \.hidpi)
        modes = all.filter { !dropLow || $0.hidpi || ResolutionChoice($0) == current }
        fitMode = model.fitMode
        self.fitTitle = fitTitle
        select = { [weak model] in model?.setResolution($0) }
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.selection == b.selection && a.modes == b.modes && a.fitMode == b.fitMode && a.fitTitle == b.fitTitle
    }

    public var body: some View {
        #if os(iOS)
        // iPhone menus are narrow: "1280 × 720 (low resolution)" wrapped onto two big lines. A
        // Toggle shows the menu's checkmark and puts its second Text on the smaller subtitle line.
        Section {
            option(.host, "The Mac's Own")
            option(.fit, fitTitle, fitMode.map { "\($0.widthPt) × \($0.heightPt)" })
        }
        Section {
            ForEach(modes, id: \.self) { m in
                option(ResolutionChoice(m), "\(m.widthPt) × \(m.heightPt)", m.hidpi ? nil : "Low resolution")
            }
        }
        #else
        Picker("Resolution", selection: Binding(get: { selection }, set: { select($0) })) {
            Text("The Mac's Own").tag(ResolutionChoice.host)
            Text(fitMode.map { "\(fitTitle) (\($0.widthPt) × \($0.heightPt))" } ?? fitTitle).tag(ResolutionChoice.fit)
            Divider()
            ForEach(modes, id: \.self) { m in
                Text("\(m.widthPt) × \(m.heightPt)\(m.hidpi ? "" : " (low resolution)")").tag(ResolutionChoice(m))
            }
        }
        .pickerStyle(.inline)
        #endif
    }

    #if os(iOS)
    private func option(_ choice: ResolutionChoice, _ title: String, _ detail: String? = nil) -> some View {
        Toggle(isOn: Binding(get: { selection == choice }, set: { if $0 { select(choice) } })) {
            Text(title)
            if let detail { Text(detail) }
        }
    }
    #endif
}
