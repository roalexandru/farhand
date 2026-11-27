import SwiftUI

#if os(macOS)
import AppKit

/// SwiftUI host for the Metal video view (owned by `RemoteSessionModel`).
public struct VideoSurface: NSViewRepresentable {
    let view: FarhandVideoView
    public init(view: FarhandVideoView) { self.view = view }
    public func makeNSView(context: Context) -> FarhandVideoView { view }
    public func updateNSView(_ nsView: FarhandVideoView, context: Context) {}
}
#else
import UIKit

public struct VideoSurface: UIViewRepresentable {
    let view: FarhandVideoView
    public init(view: FarhandVideoView) { self.view = view }
    public func makeUIView(context: Context) -> FarhandVideoView { view }
    public func updateUIView(_ uiView: FarhandVideoView, context: Context) {}
}
#endif
