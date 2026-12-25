import AppKit
import Testing
@testable import ScreenshotApp

@MainActor
struct MenuBarTests {
    let application = NSApplication.shared
    let delegate = ScreenshotApp()

    @Test func statusButtonUsesAccessibleTemplateIcon() throws {
        let button = NSButton()
        delegate.configureStatusButton(button)

        let icon = try #require(button.image)
        #expect(icon.isTemplate)
        #expect(button.imagePosition == .imageOnly)
        #expect(button.toolTip == "截图")
        #expect(button.accessibilityLabel() == "截图")
    }

    @Test func missingIconLeavesReadableButton() {
        let button = NSButton()
        delegate.configureStatusButton(button, icon: nil)

        #expect(button.image == nil)
        #expect(button.imagePosition == .noImage)
        #expect(button.title == "截图")
        #expect(button.accessibilityLabel() == "截图")
    }

    @Test func menuAndSettingsStayAvailableWithoutHotKey() throws {
        let menu = delegate.makeMenu()
        menu.update()

        let commands = menu.items.filter { !$0.isSeparatorItem }
        #expect(commands.map(\.title) == ["截图", "设置…", "关于截图", "退出"])
        for title in ["截图", "设置…"] {
            let item = try #require(menu.item(withTitle: title))
            #expect(item.isEnabled)
            #expect(item.target === delegate)
            #expect(item.keyEquivalent.isEmpty)
        }
        #expect(menu.item(withTitle: "截图")?.action == #selector(ScreenshotApp.captureFromMenu(_:)))
        #expect(menu.item(withTitle: "设置…")?.action == #selector(ScreenshotApp.showSettings(_:)))
    }

    @Test func menuDisplaysOnlyRegisteredShortcutAndWaitsForClose() async throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.granted = true
        let registry = TestHotKeyRegistry()
        registry.blocked = .standard
        let hotKey = GlobalHotKey(registry: registry, defaults: harness.defaults)
        let delegate = ScreenshotApp(hotKey: hotKey, access: harness.access, coordinator: harness.coordinator)
        #expect(!hotKey.start())
        let menu = delegate.makeMenu()
        let item = try #require(menu.item(withTitle: "截图"))
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.isEnabled)
        registry.blocked = nil
        #expect(hotKey.start())
        delegate.menuNeedsUpdate(menu)
        #expect(item.keyEquivalent == CaptureShortcut.standard.keyName.lowercased())
        #expect(item.keyEquivalentModifierMask == [.command, .control])

        hotKey.beginRecording()
        delegate.captureFromMenu(item)
        hotKey.cancelRecording()
        await drainMainQueue()
        #expect(harness.batches.isEmpty)
        delegate.menuWillOpen(menu)
        delegate.captureFromMenu(item)
        await drainMainQueue()
        #expect(harness.batches.isEmpty)
        delegate.menuDidClose(menu)
        delegate.captureFromMenu(item)
        #expect(harness.batches.isEmpty)
        await drainMainQueue()
        #expect(harness.batches.count == 1)
        #expect(harness.coordinator.source == .menu)
        harness.coordinator.cancel()
        registry.onEvent?(try #require(registry.registrations.keys.first), true)
        await drainMainQueue()
        #expect(harness.batches.count == 2)
        #expect(harness.coordinator.source == .hotKey)
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func aboutAndQuitHaveLiveTargets() throws {
        let menu = delegate.makeMenu()
        menu.update()

        let about = try #require(menu.item(withTitle: "关于截图"))
        #expect(about.isEnabled)
        #expect(about.target === delegate)
        #expect(about.action == #selector(ScreenshotApp.showAboutPanel(_:)))
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(application))

        let quit = try #require(menu.item(withTitle: "退出"))
        #expect(quit.isEnabled)
        #expect(quit.target === application)
        #expect(quit.action == #selector(NSApplication.terminate(_:)))
    }
}
