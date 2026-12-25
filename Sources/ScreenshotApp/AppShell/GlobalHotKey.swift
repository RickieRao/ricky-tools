import AppKit
import Carbon.HIToolbox

@MainActor
protocol HotKeyRegistering: AnyObject {
    var onEvent: ((_ identifier: UInt32, _ pressed: Bool) -> Void)? { get set }
    func register(_ shortcut: CaptureShortcut, identifier: UInt32) -> Bool
    func unregister(_ identifier: UInt32) -> Bool
    func stop()
}

@MainActor
final class CarbonHotKeyRegistry: HotKeyRegistering {
    // 本应用热键事件的四字符签名 "Shot"。
    private static let signature: OSType = 0x53686F74
    private var handler: EventHandlerRef?
    private var registrations: [UInt32: EventHotKeyRef] = [:]
    var onEvent: ((UInt32, Bool) -> Void)?

    private func installHandler() -> Bool {
        if handler != nil { return true }
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let callback: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
            )
            let registry = Unmanaged<CarbonHotKeyRegistry>.fromOpaque(context).takeUnretainedValue()
            let pressed = GetEventKind(event) == kEventHotKeyPressed
            let key = identifier
            return MainActor.assumeIsolated {
                guard status == noErr, key.signature == CarbonHotKeyRegistry.signature,
                      registry.registrations[key.id] != nil else { return OSStatus(eventNotHandledErr) }
                registry.onEvent?(key.id, pressed)
                return noErr
            }
        }
        return InstallEventHandler(
            GetApplicationEventTarget(), callback, events.count, &events,
            Unmanaged.passUnretained(self).toOpaque(), &handler
        ) == noErr
    }

    func register(_ shortcut: CaptureShortcut, identifier: UInt32) -> Bool {
        guard registrations[identifier] == nil, installHandler() else { return false }
        var modifiers: UInt32 = 0
        if shortcut.modifiers.contains(.command) { modifiers |= UInt32(cmdKey) }
        if shortcut.modifiers.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if shortcut.modifiers.contains(.control) { modifiers |= UInt32(controlKey) }
        if shortcut.modifiers.contains(.option) { modifiers |= UInt32(optionKey) }
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), modifiers, EventHotKeyID(signature: Self.signature, id: identifier),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference
        )
        guard status == noErr, let reference else { return false }
        registrations[identifier] = reference
        return true
    }

    func unregister(_ identifier: UInt32) -> Bool {
        guard let reference = registrations[identifier], UnregisterEventHotKey(reference) == noErr else {
            return false
        }
        registrations.removeValue(forKey: identifier)
        return true
    }

    func stop() {
        for reference in registrations.values { UnregisterEventHotKey(reference) }
        registrations.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    isolated deinit { stop() }
}

@MainActor
final class GlobalHotKey {
    enum ChangeResult { case applied, invalid, unavailable }

    private let registry: HotKeyRegistering
    private let defaults: UserDefaults
    private let preferenceKey = "captureShortcut"
    private var lastIdentifier: UInt32 = 0
    private var active: (identifier: UInt32, shortcut: CaptureShortcut)?
    private var isDown = false
    private(set) var isRecording = false

    var current: CaptureShortcut? { active?.shortcut }
    var onPress: (() -> Void)?
    var onChange: (() -> Void)?

    init(registry: HotKeyRegistering = CarbonHotKeyRegistry(), defaults: UserDefaults = .standard) {
        self.registry = registry
        self.defaults = defaults
        registry.onEvent = { [weak self] identifier, pressed in
            guard let self, active?.identifier == identifier, pressed != isDown else { return }
            isDown = pressed
            guard pressed else { return }
            // 录入相同组合时 Carbon 会先拿到事件，设置窗口不一定能收到 keyDown。
            if isRecording { cancelRecording() } else { onPress?() }
        }
    }

    func start() -> Bool {
        var shortcut = CaptureShortcut.standard
        if let saved = defaults.dictionary(forKey: preferenceKey),
           let keyCode = saved["keyCode"] as? UInt16, let modifiers = saved["modifiers"] as? UInt {
            let candidate = CaptureShortcut(keyCode: keyCode, modifiers: .init(rawValue: modifiers))
            if candidate.isAllowed { shortcut = candidate }
        }
        return apply(shortcut) == .applied
    }

    func beginRecording() {
        isRecording = true
        onChange?()
    }

    func cancelRecording() {
        guard isRecording else { return }
        isRecording = false
        onChange?()
    }

    func apply(_ shortcut: CaptureShortcut) -> ChangeResult {
        defer { onChange?() }
        if shortcut == current {
            isRecording = false
            return .applied
        }
        guard shortcut.isAllowed else { return .invalid }
        lastIdentifier += 1
        let identifier = lastIdentifier
        guard registry.register(shortcut, identifier: identifier) else { return .unavailable }
        if let old = active, !registry.unregister(old.identifier) {
            _ = registry.unregister(identifier)
            return .unavailable
        }
        active = (identifier, shortcut)
        isDown = false
        isRecording = false
        defaults.set(["keyCode": UInt(shortcut.keyCode), "modifiers": shortcut.modifiers.rawValue],
                     forKey: preferenceKey)
        return .applied
    }

    func stop() {
        active = nil
        isRecording = false
        isDown = false
        registry.stop()
    }
}
