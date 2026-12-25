import AppKit
import Carbon.HIToolbox
import Testing
@testable import ScreenshotApp

@MainActor
final class TestHotKeyRegistry: HotKeyRegistering {
    var onEvent: ((UInt32, Bool) -> Void)?
    var registrations = [UInt32: CaptureShortcut]()
    var blocked: CaptureShortcut?
    var cannotRemove: UInt32?

    func register(_ shortcut: CaptureShortcut, identifier: UInt32) -> Bool {
        guard blocked != shortcut, !registrations.values.contains(shortcut) else { return false }
        registrations[identifier] = shortcut
        return true
    }

    func unregister(_ identifier: UInt32) -> Bool {
        guard cannotRemove != identifier else { return false }
        return registrations.removeValue(forKey: identifier) != nil
    }

    func stop() { registrations.removeAll() }
}

@MainActor
struct HotKeyTests {
    let application = NSApplication.shared
    let registry = TestHotKeyRegistry()
    let replacement = CaptureShortcut(keyCode: UInt16(kVK_ANSI_B), modifiers: [.command, .control, .shift])

    private func withPreferences(_ body: (GlobalHotKey, UserDefaults) throws -> Void) rethrows {
        let suite = "test.hotkey.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(GlobalHotKey(registry: registry, defaults: defaults), defaults)
    }

    @Test func requiresControlOrCommandAndProtectsStandardCommands() {
        for key in [kVK_ANSI_C, kVK_ANSI_S, kVK_ANSI_Z, kVK_ANSI_Q, kVK_Command, kVK_Escape] {
            #expect(!CaptureShortcut(keyCode: UInt16(key), modifiers: .command).isAllowed)
        }
        #expect(!CaptureShortcut(keyCode: UInt16(kVK_ANSI_A), modifiers: [.shift, .option]).isAllowed)
        #expect(CaptureShortcut.standard.isAllowed)
        #expect(CaptureShortcut.standard.displayName == "⌃⌘" + CaptureShortcut.standard.keyName)
        let function = CaptureShortcut(keyCode: UInt16(kVK_F12), modifiers: [.control, .function])
        #expect(function.displayName == "⌃F12")
        #expect(function.modifiers == .control)
    }

    @Test func startupConflictCanRecoverAndReplacementPersistsUntilReset() {
        withPreferences { hotKey, defaults in
            registry.blocked = .standard
            #expect(!hotKey.start())
            #expect(hotKey.current == nil)
            #expect(hotKey.apply(replacement) == .applied)
            #expect(hotKey.apply(.standard) == .unavailable)
            #expect(hotKey.current == replacement)
            hotKey.stop()
            registry.blocked = nil
            let reopened = GlobalHotKey(registry: registry, defaults: defaults)
            #expect(reopened.start())
            #expect(reopened.current == replacement)
            #expect(reopened.apply(.standard) == .applied)
            #expect(Array(registry.registrations.values) == [.standard])
            reopened.stop()
            #expect(hotKey.start())
            #expect(hotKey.current == .standard)
        }
    }

    @Test func conflictOrCleanupFailureLeavesOldRegistrationAndPreferenceIntact() throws {
        try withPreferences { hotKey, defaults in
            #expect(hotKey.start())
            let original = try #require(registry.registrations.keys.first)
            #expect(hotKey.apply(.standard) == .applied)
            hotKey.beginRecording()
            registry.blocked = replacement
            #expect(hotKey.apply(replacement) == .unavailable)
            registry.blocked = nil
            registry.cannotRemove = original
            #expect(hotKey.apply(replacement) == .unavailable)
            #expect(registry.registrations == [original: .standard])
            #expect(hotKey.current == .standard)
            hotKey.stop()
            let reopened = GlobalHotKey(registry: registry, defaults: defaults)
            #expect(reopened.start())
            #expect(reopened.current == .standard)
        }
    }

    @Test func suppressesHeldStaleAndRecordedHotKeysUntilNextPress() throws {
        try withPreferences { hotKey, _ in
            #expect(hotKey.start())
            var count = 0
            hotKey.onPress = { count += 1 }
            let original = try #require(registry.registrations.keys.first)
            hotKey.beginRecording()
            registry.onEvent?(original, true)
            #expect(!hotKey.isRecording)
            registry.onEvent?(original, true)
            #expect(count == 0)
            registry.onEvent?(original, false)
            registry.onEvent?(original, true)
            registry.onEvent?(original, true)
            #expect(count == 1)
            #expect(hotKey.apply(replacement) == .applied)
            registry.onEvent?(original, false)
            registry.onEvent?(original, true)
            #expect(count == 1)
            let newIdentifier = try #require(registry.registrations.keys.first)
            registry.onEvent?(newIdentifier, true)
            registry.onEvent?(newIdentifier, false)
            registry.onEvent?(newIdentifier, true)
            #expect(count == 3)
            hotKey.stop()
            registry.onEvent?(newIdentifier, true)
            #expect(count == 3)
        }
    }

    @Test func settingsCancelOrCommitOnlyDuringRecording() {
        withPreferences { hotKey, _ in
            #expect(hotKey.start())
            let settings = SettingsController(hotKey: hotKey, hasPermission: { false })
            hotKey.onChange = { [weak settings] in settings?.refreshShortcut() }
            hotKey.beginRecording()
            settings.record(CaptureShortcut(keyCode: UInt16(kVK_Escape), modifiers: []))
            settings.record(replacement)
            #expect(!hotKey.isRecording)
            #expect(hotKey.current == .standard)
            hotKey.beginRecording()
            settings.record(CaptureShortcut(keyCode: UInt16(kVK_ANSI_C), modifiers: .command))
            #expect(hotKey.isRecording)
            settings.record(replacement)
            #expect(!hotKey.isRecording)
            #expect(hotKey.current == replacement)
        }
    }
}
