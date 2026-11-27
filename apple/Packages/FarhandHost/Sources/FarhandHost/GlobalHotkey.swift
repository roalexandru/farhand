import Carbon.HIToolbox
import Foundation

/// System-wide hotkey via Carbon RegisterEventHotKey (needs no permission).
/// Default ⌃⌥⌘. is the emergency stop on the host: it ends the session and
/// pauses remote control until the owner resumes it (security review F-11).
/// Registration can fail (another app owns the combination), so callers must
/// check `isRegistered` before advertising the shortcut.
public final class GlobalHotkey {
    public static let defaultKeyCode = UInt32(kVK_ANSI_Period)
    public static let defaultModifiers = UInt32(controlKey | optionKey | cmdKey)
    public static let displayString = "⌃⌥⌘."

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var nextID: UInt32 = 1
    private let id: UInt32
    /// The first non-zero status from installing the handler or registering the key.
    public private(set) var status: OSStatus = noErr

    public init(keyCode: UInt32 = GlobalHotkey.defaultKeyCode, modifiers: UInt32 = GlobalHotkey.defaultModifiers, action: @escaping () -> Void) {
        self.action = action
        id = Self.nextID
        Self.nextID += 1
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let this = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
            guard hk.id == this.id else { return OSStatus(eventNotHandledErr) }
            this.action()
            return noErr
        }, 1, &spec, me, &handler)
        guard installed == noErr else {
            status = installed
            handler = nil
            return
        }
        let hkID = EventHotKeyID(signature: OSType(0x4648_4B59), id: id) // 'FHKY'
        // Fails with eventHotKeyExistsErr when another app holds the combination exclusively.
        let registered = RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        if registered != noErr {
            status = registered
            ref = nil
        }
    }

    /// True only when the key is registered and its handler is installed.
    public var isRegistered: Bool { ref != nil && handler != nil }

    /// Why the shortcut isn't available, for the menu and Settings; nil when it works.
    public var failureDescription: String? {
        isRegistered ? nil : Self.describe(status)
    }

    static func describe(_ status: OSStatus) -> String {
        switch Int(status) {
        case eventHotKeyExistsErr: "another app is already using \(displayString)"
        case eventHotKeyInvalidErr: "\(displayString) isn't a valid shortcut"
        default: "the system refused to register \(displayString) (error \(status))"
        }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
