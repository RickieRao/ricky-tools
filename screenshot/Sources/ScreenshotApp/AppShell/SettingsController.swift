import AppKit

// 录入只拦截设置窗口自己的事件，包括会被菜单优先处理的组合键。
@MainActor
private final class ShortcutWindow: NSWindow {
    var record: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if record?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if record?(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
final class SettingsController: NSObject, NSWindowDelegate {
    private let hotKey: GlobalHotKey
    private let hasPermission: () -> Bool
    private let window = ShortcutWindow(
        contentRect: NSRect(x: 0, y: 0, width: 450, height: 200),
        styleMask: [.titled, .closable], backing: .buffered, defer: false
    )
    private let shortcutButton = NSButton(title: "", target: nil, action: nil)
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let permission = NSTextField(labelWithString: "")

    init(hotKey: GlobalHotKey, hasPermission: @escaping () -> Bool) {
        self.hotKey = hotKey
        self.hasPermission = hasPermission
        super.init()
        window.title = "截图设置"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.record = { [weak self] event in
            guard let self, hotKey.isRecording, event.type == .keyDown else { return false }
            if !event.isARepeat {
                record(CaptureShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags))
            }
            return true
        }

        shortcutButton.target = self
        shortcutButton.action = #selector(toggleRecording)
        shortcutButton.setAccessibilityLabel("录入截图快捷键")
        let reset = NSButton(title: "恢复默认", target: self, action: #selector(restoreDefault))
        let shortcutRow = NSStackView(views: [NSTextField(labelWithString: "截图快捷键"), shortcutButton, reset])
        shortcutRow.spacing = 12
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.maximumNumberOfLines = 2
        let check = NSButton(title: "重新检查", target: self, action: #selector(refreshPermission))
        let permissionRow = NSStackView(views: [NSTextField(labelWithString: "屏幕录制权限"), permission, check])
        permissionRow.spacing = 12
        let divider = NSBox()
        divider.boxType = .separator
        let stack = NSStackView(views: [shortcutRow, hint, divider, permissionRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window.contentView else { return }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            stack.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -48),
            shortcutButton.widthAnchor.constraint(equalToConstant: 170),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hint.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        window.center()
    }

    func show(recording: Bool = false) {
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        if recording { hotKey.beginRecording() }
        refreshShortcut()
        refreshPermission()
    }

    func windowDidResignKey(_ notification: Notification) { hotKey.cancelRecording() }
    func windowWillClose(_ notification: Notification) { hotKey.cancelRecording() }

    @objc private func toggleRecording() {
        if hotKey.isRecording { hotKey.cancelRecording() } else { hotKey.beginRecording() }
    }

    @objc private func restoreDefault() { apply(.standard) }

    func record(_ shortcut: CaptureShortcut) {
        guard hotKey.isRecording else { return }
        if shortcut.isEscape { hotKey.cancelRecording() } else { apply(shortcut) }
    }

    private func apply(_ shortcut: CaptureShortcut) {
        switch hotKey.apply(shortcut) {
        case .applied: return
        case .invalid: hint.stringValue = "请包含 ⌘ 或 ⌃，避开复制、保存、撤销和退出等常用快捷键。"
        case .unavailable:
            let fallback = hotKey.current.map { "仍使用 \($0.displayName)。" } ?? "可从菜单栏截图。"
            hint.stringValue = "\(shortcut.displayName) 不可用，请更换组合键。\(fallback)"
        }
        hint.textColor = .systemRed
    }

    func refreshShortcut() {
        let current = hotKey.current?.displayName ?? "未设置"
        shortcutButton.title = hotKey.isRecording ? "请按组合键…" : current
        hint.textColor = .secondaryLabelColor
        hint.stringValue = hotKey.isRecording
            ? "请按含 ⌘ 或 ⌃ 的组合键，按 Esc 取消。当前为\(current)。"
            : "点按快捷键即可修改。默认使用 \(CaptureShortcut.standard.displayName)。"
    }

    @objc func refreshPermission() {
        permission.stringValue = hasPermission() ? "已获得" : "尚未获得"
    }
}
