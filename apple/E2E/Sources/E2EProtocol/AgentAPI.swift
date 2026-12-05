import Foundation

/// The agent's HTTP API (JSON over 127.0.0.1:8790 inside the VM, forwarded to the
/// host by scripts/e2e-vm.sh). Coordinates are global display points, top-left origin.
public enum AgentAPI {
    public static let defaultPort: UInt16 = 8790

    public enum Path {
        public static let health = "/health"
        public static let prompts = "/prompts/allow"
        public static let targetShow = "/target/show"
        public static let targetState = "/target/state"
        public static let pasteboard = "/pasteboard"
        public static let pasteboardSet = "/pasteboard/set"
        public static let filesMake = "/files/make"
        public static let downloads = "/files/downloads"
        public static let downloadsClear = "/files/downloads/clear"
        public static let forceQuit = "/forcequit"
        public static let forceQuitClose = "/forcequit/close"
        public static let farhand = "/farhand"
        public static let pairLink = "/farhand/pair/link"
        public static let pairState = "/farhand/pair/state"
        public static let pairApprove = "/farhand/pair/approve"
        public static let pairClose = "/farhand/pair/close"
        public static let revoke = "/farhand/revoke"
        public static let defaults = "/farhand/defaults"
        public static let menu = "/farhand/menu"
        /// Opens the menu bar menu and leaves it open (screenshots: scripts/ux-tour.sh).
        public static let menuOpen = "/farhand/menu/open"
        public static let unpause = "/farhand/unpause"
        /// Body Flag: pauses (true) or resumes (false) sharing from the menu.
        public static let pause = "/farhand/pause"
        public static let hotkeyEnd = "/keys/end-session-hotkey"
        /// Body Flag: holds (true) or releases (false) the Option key.
        public static let option = "/keys/option"
        /// Locks the session (⌃⌘Q). Unlocking needs the password: the VM is restarted instead.
        public static let lockScreen = "/keys/lock"
        public static let shell = "/shell"
        /// Body Prefix(prefix: bundle ID) → ShellResult with the app's AX outline.
        public static let axDump = "/debug/ax"
    }
}

public struct Rect: Codable, Sendable, Equatable {
    public var x, y, w, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public var midX: Double { x + w / 2 }
    public var midY: Double { y + h / 2 }
}

public struct Health: Codable, Sendable {
    public var ok: Bool
    public var axTrusted: Bool
    public var postEventAllowed: Bool
    public var screen: Rect
    public var user: String
    public init(ok: Bool, axTrusted: Bool, postEventAllowed: Bool, screen: Rect, user: String) {
        self.ok = ok; self.axTrusted = axTrusted; self.postEventAllowed = postEventAllowed; self.screen = screen; self.user = user
    }
}

public struct Click: Codable, Sendable, Equatable {
    public var x, y: Double
    public var button: Int
    public var count: Int
    public init(x: Double, y: Double, button: Int, count: Int) { self.x = x; self.y = y; self.button = button; self.count = count }
}

public struct TargetState: Codable, Sendable {
    /// Top half of the target window: records clicks and scrolls.
    public var pad: Rect
    /// Bottom half: a plain text view that records typing.
    public var textArea: Rect
    public var text: String
    public var clicks: [Click]
    public var scrollY: Double
    public var isKeyWindow: Bool
    public init(pad: Rect, textArea: Rect, text: String, clicks: [Click], scrollY: Double, isKeyWindow: Bool) {
        self.pad = pad; self.textArea = textArea; self.text = text; self.clicks = clicks; self.scrollY = scrollY; self.isKeyWindow = isKeyWindow
    }
}

public struct PasteboardState: Codable, Sendable {
    public var text: String?
    public var files: [String]
    public var imageSize: [Double]?
    public var types: [String]
    public init(text: String?, files: [String], imageSize: [Double]?, types: [String]) {
        self.text = text; self.files = files; self.imageSize = imageSize; self.types = types
    }
}

public struct PasteboardSet: Codable, Sendable {
    public var text: String?
    public var file: String?
    public init(text: String? = nil, file: String? = nil) { self.text = text; self.file = file }
}

public struct FileInfo: Codable, Sendable {
    public var path: String
    public var size: Int
    public var sha256: String
    public var quarantine: String?
    public init(path: String, size: Int, sha256: String, quarantine: String?) {
        self.path = path; self.size = size; self.sha256 = sha256; self.quarantine = quarantine
    }
}

public struct MakeFile: Codable, Sendable {
    public var name: String
    public var size: Int
    public init(name: String, size: Int) { self.name = name; self.size = size }
}

public struct Prefix: Codable, Sendable {
    public var prefix: String
    public init(prefix: String) { self.prefix = prefix }
}

public struct Flag: Codable, Sendable {
    public var value: Bool
    public init(_ value: Bool) { self.value = value }
}

public struct WindowInfo: Codable, Sendable {
    public var layer: Int
    public var bounds: Rect
    public init(layer: Int, bounds: Rect) { self.layer = layer; self.bounds = bounds }
}

public struct FarhandState: Codable, Sendable {
    public var running: Bool
    public var pid: Int32?
    /// On-screen windows owned by Farhand (owner name only; titles need Screen Recording).
    public var windows: [WindowInfo]
    /// The amber "being controlled" banner: a Farhand panel at status-bar level wider
    /// than a status item.
    public var bannerVisible: Bool
    /// The privacy screen's cover (panels titled "Farhand privacy screen"): how many.
    public var privacyCovers: Int
    public init(running: Bool, pid: Int32?, windows: [WindowInfo], bannerVisible: Bool, privacyCovers: Int = 0) {
        self.running = running; self.pid = pid; self.windows = windows; self.bannerVisible = bannerVisible
        self.privacyCovers = privacyCovers
    }
}

public struct Invite: Codable, Sendable {
    public var url: String
    public init(url: String) { self.url = url }
}

public struct Texts: Codable, Sendable {
    public var texts: [String]
    public init(texts: [String]) { self.texts = texts }
}

public struct Code: Codable, Sendable {
    public var code: String
    public init(code: String) { self.code = code }
}

public struct Names: Codable, Sendable {
    public var names: [String]
    public init(names: [String]) { self.names = names }
}

public struct DefaultValue: Codable, Sendable {
    public var key: String
    public var bool: Bool?
    public var string: String?
    public init(key: String, bool: Bool? = nil, string: String? = nil) { self.key = key; self.bool = bool; self.string = string }
}

public struct ShellCommand: Codable, Sendable {
    public var command: String
    public init(command: String) { self.command = command }
}

public struct ShellResult: Codable, Sendable {
    public var status: Int32
    public var output: String
    public init(status: Int32, output: String) { self.status = status; self.output = output }
}

public struct Empty: Codable, Sendable {
    public init() {}
}

public struct AgentError: Codable, Sendable, Error, CustomStringConvertible {
    public var error: String
    public init(_ error: String) { self.error = error }
    public var description: String { error }
}
