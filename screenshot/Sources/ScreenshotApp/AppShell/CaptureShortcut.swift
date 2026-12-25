import AppKit
import Carbon.HIToolbox

struct CaptureShortcut: Equatable {
    static let standard = CaptureShortcut(keyCode: UInt16(kVK_ANSI_A), modifiers: [.control, .command])
    static let supportedModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.supportedModifiers)
    }

    var isEscape: Bool { keyCode == kVK_Escape }

    @MainActor var isAllowed: Bool {
        guard !modifiers.isDisjoint(with: [.control, .command]), !keyName.isEmpty else { return false }
        if modifiers == .command || modifiers == [.command, .shift] {
            let reserved = [kVK_ANSI_C, kVK_ANSI_S, kVK_ANSI_Z, kVK_ANSI_Q]
            return !reserved.contains(Int(keyCode)) && !["C", "S", "Z", "Q"].contains(keyName)
        }
        return true
    }

    @MainActor var displayName: String {
        var label = ""
        if modifiers.contains(.control) { label += "⌃" }
        if modifiers.contains(.option) { label += "⌥" }
        if modifiers.contains(.shift) { label += "⇧" }
        if modifiers.contains(.command) { label += "⌘" }
        if let index = functionKeyIndex { return label + "F\(index + 1)" }
        return label + (keyCode == kVK_Space ? "空格" : keyName)
    }

    private var functionKeyIndex: Int? {
        [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ].firstIndex(of: Int(keyCode))
    }

    // 持久化和注册用物理键码。重新打开菜单或设置时按当前键盘布局生成文字。
    @MainActor var keyName: String {
        switch Int(keyCode) {
        case kVK_Space: return " "
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Escape, kVK_Command, kVK_Shift, kVK_CapsLock, kVK_Option, kVK_Control,
             kVK_RightCommand, kVK_RightShift, kVK_RightOption, kVK_RightControl, kVK_Function: return ""
        default: break
        }
        if let index = functionKeyIndex, let scalar = UnicodeScalar(NSF1FunctionKey + index) {
            return String(scalar)
        }
        guard keyCode < 128, let layout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData)
        else { return "" }
        return withExtendedLifetime(layout) {
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
            guard let bytes = CFDataGetBytePtr(data) else { return "" }
            let keyboard = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 8)
            let status = UCKeyTranslate(
                keyboard, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                characters.count, &length, &characters
            )
            guard status == noErr, length == 1, let scalar = UnicodeScalar(characters[0]),
                  !CharacterSet.controlCharacters.contains(scalar) else { return "" }
            return String(scalar).uppercased()
        }
    }
}
