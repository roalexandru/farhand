import Carbon.HIToolbox
import Foundation

/// System-wide hotkey via Carbon RegisterEventHotKey (needs no permission).
/// Default ⌃⌥⌘. ends the session on the host.
public final class GlobalHotkey {
    public static let defaultKeyCode = UInt32(kVK_ANSI_Period)
    public static let defaultModifiers = UInt32(controlKey | optionKey | cmdKey)
    public static let displayString = "⌃⌥⌘."

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var nextID: UInt32 = 1
    private let id: UInt32

    public init(keyCode: UInt32 = GlobalHotkey.defaultKeyCode, modifiers: UInt32 = GlobalHotkey.defaultModifiers, action: @escaping () -> Void) {
        self.action = action
        id = Self.nextID
        Self.nextID += 1
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let this = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
            guard hk.id == this.id else { return OSStatus(eventNotHandledErr) }
            this.action()
            return noErr
        }, 1, &spec, me, &handler)
        let hkID = EventHotKeyID(signature: OSType(0x4648_4B59), id: id) // 'FHKY'
        RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
    }

    public var isRegistered: Bool { ref != nil }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
