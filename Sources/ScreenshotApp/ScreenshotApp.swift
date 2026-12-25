import AppKit

@main
@MainActor
final class ScreenshotApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let appName = "截图"
    private var statusItem: NSStatusItem?
    private let hotKey: GlobalHotKey
    private let access: ScreenRecordingAccess
    private var settings: SettingsController?
    private var lastExternalApplication: NSRunningApplication?
    private weak var trackingMenu: NSMenu?
    private var pendingCapture: (source: CaptureCoordinator.Source, origin: NSRunningApplication?)?
    private lazy var coordinator = CaptureCoordinator(
        access: access, interface: CaptureWindows(),
        capture: { [weak self] batch in batch.start(statusWindow: self?.statusItem?.button?.window) }
    )

    init(
        hotKey: GlobalHotKey = GlobalHotKey(),
        access: ScreenRecordingAccess = ScreenRecordingAccess(),
        coordinator: CaptureCoordinator? = nil
    ) {
        self.hotKey = hotKey
        self.access = access
        super.init()
        if let coordinator { self.coordinator = coordinator }
        hotKey.onPress = { [weak self] in self?.requestCapture(from: .hotKey) }
        hotKey.onChange = { [weak self] in
            guard let self else { return }
            settings?.refreshShortcut()
            if let menu = statusItem?.menu, trackingMenu == nil { menuNeedsUpdate(menu) }
        }
    }

    static func main() {
        let application = NSApplication.shared
        let delegate = ScreenshotApp()
        application.delegate = delegate
        // NSApplication 对代理只持有弱引用。
        withExtendedLifetime(delegate) {
            application.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        rememberFrontmostApplication()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(rememberFrontmostApplication),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button { configureStatusButton(button) }
        item.menu = makeMenu()
        statusItem = item
        if !hotKey.start() {
            let alert = NSAlert()
            alert.messageText = "截图快捷键不可用，请更换组合键，或从菜单栏截图"
            alert.addButton(withTitle: "修改快捷键")
            alert.addButton(withTitle: "稍后")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { openSettings(recording: true) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        pendingCapture = nil
        coordinator.cancel()
        hotKey.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        coordinator.applicationBecameActive()
        settings?.refreshPermission()
        settings?.refreshShortcut()
    }

    func applicationDidResignActive(_ notification: Notification) {
        coordinator.applicationResignedActive()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func configureStatusButton(
        _ button: NSButton,
        icon: NSImage? = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: appName)
    ) {
        icon?.isTemplate = true
        button.image = icon
        button.title = icon == nil ? Self.appName : ""
        button.imagePosition = icon == nil ? .noImage : .imageOnly
        button.toolTip = Self.appName
        button.setAccessibilityLabel(Self.appName)
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: Self.appName)
        menu.autoenablesItems = false
        menu.delegate = self
        menu.addItem(withTitle: "截图", action: #selector(captureFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let about = menu.addItem(withTitle: "关于截图", action: #selector(showAboutPanel), keyEquivalent: "")
        about.target = self
        let quit = menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApplication.shared
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let capture = menu.item(withTitle: "截图")
        capture?.keyEquivalent = hotKey.current?.keyName.lowercased() ?? ""
        capture?.keyEquivalentModifierMask = hotKey.current?.modifiers ?? []
        capture?.isEnabled = !hotKey.isRecording
        menu.item(withTitle: "设置…")?.isEnabled = !coordinator.isBusy
        menu.item(withTitle: "关于截图")?.isEnabled = !coordinator.isBusy
    }

    func menuWillOpen(_ menu: NSMenu) {
        rememberFrontmostApplication()
        trackingMenu = menu
    }

    func menuDidClose(_ menu: NSMenu) {
        trackingMenu = nil
        if pendingCapture != nil { scheduleCapture() }
    }

    @objc func captureFromMenu(_ sender: NSMenuItem) { requestCapture(from: .menu) }

    private func requestCapture(from source: CaptureCoordinator.Source) {
        guard pendingCapture == nil, !hotKey.isRecording, !coordinator.isBusy else { return }
        if trackingMenu == nil { rememberFrontmostApplication() }
        pendingCapture = (source, lastExternalApplication)
        if let trackingMenu {
            if source == .hotKey { trackingMenu.cancelTrackingWithoutAnimation() }
        } else {
            scheduleCapture()
        }
    }

    // 菜单动作可能在 menuDidClose 前或后到达。等跟踪结束并让出当前事件，再做权限检查与取图。
    private func scheduleCapture() {
        DispatchQueue.main.async { [weak self] in
            guard let self, trackingMenu == nil, let request = pendingCapture else { return }
            pendingCapture = nil
            guard !hotKey.isRecording else { return }
            coordinator.begin(from: request.source) { [origin = request.origin] in
                guard let origin, !origin.isTerminated, NSApp.isActive,
                      NSWorkspace.shared.frontmostApplication == .current else { return }
                NSApp.yieldActivation(to: origin)
                origin.activate(from: .current, options: [])
            }
        }
    }

    @objc private func rememberFrontmostApplication() {
        if let app = NSWorkspace.shared.frontmostApplication, app != .current {
            if let previous = lastExternalApplication, app != previous {
                coordinator.externalApplicationChanged()
            }
            lastExternalApplication = app
        }
    }

    @objc func showSettings(_ sender: NSMenuItem) { openSettings(recording: false) }

    private func openSettings(recording: Bool) {
        guard !coordinator.isBusy else { return }
        if settings == nil { settings = SettingsController(hotKey: hotKey, hasPermission: access.preflight) }
        settings?.show(recording: recording)
    }

    @objc func showAboutPanel(_ sender: NSMenuItem) {
        guard !coordinator.isBusy else { return }
        let application = NSApplication.shared
        application.activate()
        application.orderFrontStandardAboutPanel(options: [.applicationName: Self.appName])
    }
}
