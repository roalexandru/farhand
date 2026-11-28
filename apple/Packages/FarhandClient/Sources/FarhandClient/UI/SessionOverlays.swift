import FarhandCore
import SwiftUI

/// Placeholder that shows the last screenshot of the host, blurred while
/// connecting, and sharpens away when the first live frame arrives.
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
        .allowsHitTesting(false)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) { Text(k).foregroundStyle(Theme.accent).frame(width: 44, alignment: .leading); Text(v) }
    }

    private func fmt(_ d: Double?) -> String { d.map { String(format: "%.0f", $0) } ?? "–" }
}
