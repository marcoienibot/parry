import Carbon.HIToolbox
import AppKit

struct Shortcut: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    static let standard = Shortcut(code: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey | cmdKey))
    /// F1 to F20. Their codes have no order.
    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    init(code: UInt32, modifiers: UInt32) {
        self.code = code
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        let code = Int(event.keyCode), key = event.characters(byApplyingModifiers: []) ?? ""
        guard Self.functionKeys.contains(code) || mask != 0 && ([kVK_Escape, kVK_Space].contains(code) ||
              key.count == 1 && (key.first!.isLetter || key.first!.isNumber)) else { return nil }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        self.init(code: UInt32(event.keyCode), modifiers: mask)
    }

    var description: String { description(on: TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()) }

    func description(on layout: TISInputSource?) -> String {
        var label = ""
        for (flag, symbol) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] {
            if modifiers & UInt32(flag) != 0 { label += symbol }
        }
        // The keyboard layout has no names for these.
        if let index = Self.functionKeys.firstIndex(of: Int(code)) { return label + "F\(index + 1)" }
        if code == kVK_Escape { return label + "Esc" }
        if code == kVK_Space {
            return label + Bundle(for: NSApplication.self).localizedString(forKey: "Space", value: "Space", table: "FunctionKeyNames")
        }
        // Display the physical shortcut using the current keyboard layout.
        guard let layout,
              let data = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData),
              let bytes = CFDataGetBytePtr(Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue()) else {
            return label + "?"
        }
        // As in menus, it's the letter while ⌘ is held: “R” also with a Russian layout. A few keys only have one without.
        for held in [modifiers & UInt32(cmdKey), 0] {
            var state: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            let result = UCKeyTranslate(UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self), UInt16(truncatingIfNeeded: code), UInt16(kUCKeyActionDisplay),
                                        held >> 8, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                        &state, chars.count, &length, &chars)
            if result == noErr, length > 0 { return label + String(utf16CodeUnits: chars, count: length).uppercased() }
        }
        return label + "?"
    }
}

/// A Carbon hot key reserves one combination without an input-monitoring permission.
@MainActor final class HotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var action: (() -> Void)?
    var isRegistered: Bool { reference != nil }

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == 0x50525259 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { owner.action?() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ shortcut: Shortcut) -> Bool {
        guard handler != nil else { return false }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x50525259, id: 1)
        let target = GetApplicationEventTarget()
        // A shared registration succeeds silently under another app's exclusive hot key.
        guard RegisterEventHotKey(shortcut.code, shortcut.modifiers, id, target, UInt32(kEventHotKeyExclusive), &next) == noErr,
              UnregisterEventHotKey(next) == noErr,
              RegisterEventHotKey(shortcut.code, shortcut.modifiers, id, target, 0, &next) == noErr else { return false }
        if let reference { UnregisterEventHotKey(reference) }
        reference = next
        return true
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
