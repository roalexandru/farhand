import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ServiceManagement

public struct PermissionsSnapshot: Equatable, Sendable {
    public var screenRecording: Bool
    public var accessibility: Bool
    public var launchAtLogin: Bool
    public var allGranted: Bool { screenRecording && accessibility }
    public init(screenRecording: Bool, accessibility: Bool, launchAtLogin: Bool) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.launchAtLogin = launchAtLogin
    }
}

/// Screen Recording + Accessibility checks, prompts and System Settings deep links.
public enum Permissions {
    public static let screenRecordingURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    public static let accessibilityURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    public static let loginItemsURL = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!

    public static func snapshot() -> PermissionsSnapshot {
        PermissionsSnapshot(screenRecording: CGPreflightScreenCaptureAccess(),
                            accessibility: AXIsProcessTrusted(),
                            launchAtLogin: SMAppService.mainApp.status == .enabled)
    }

    /// Shows the system prompt the first time (adds Farhand to the list), then opens Settings.
    @discardableResult
    public static func requestScreenRecording() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        let granted = CGRequestScreenCaptureAccess()
        if !granted { NSWorkspace.shared.open(screenRecordingURL) }
        return granted
    }

    @discardableResult
    public static func requestAccessibility() -> Bool {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        if !trusted { NSWorkspace.shared.open(accessibilityURL) }
        return trusted
    }

    public static func setLaunchAtLogin(_ on: Bool) throws {
        if on {
            if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
