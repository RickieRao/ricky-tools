import AppKit

private extension CapturePrompt {
    var content: (title: String, detail: String, buttons: [(String, Response)]) {
        let cancel = ("取消", Response.cancel)
        switch self {
        case .explainAccess:
            return (
                "允许截图读取屏幕", "需要读取屏幕画面才能截图。截图只在本机处理。",
                [cancel, ("申请权限", .requestAccess)]
            )
        case .needsAccess(let settingsFailed):
            let path = "在「系统设置」的「隐私与安全性」中打开「屏幕与系统音频录制」或「屏幕录制」，允许「截图」读取屏幕。"
            return (
                "尚未获得屏幕录制权限",
                (settingsFailed ? "无法自动打开系统设置。请手动" : "") + path +
                    "如果已允许但仍无法截图，请退出并重新打开「截图」，然后再次发起截图。",
                [cancel, ("申请权限", .requestAccess), ("打开系统设置", .openSettings), ("重新检查", .recheck)]
            )
        case .captureFailed:
            return (
                "这次没有取得屏幕画面，请重试",
                "请确认显示器仍然可用。如果刚刚授权，可能需要退出并重新打开「截图」。",
                [cancel, ("重试", .retry)]
            )
        case .missingEntitlements:
            return (
                "当前应用缺少屏幕采集所需的能力",
                "请检查应用的签名和权限配置后重新打开「截图」。", [cancel]
            )
        }
    }
}

@MainActor
private final class PromptButton: NSButton {
    var respond: (() -> Void)?
    @objc func choose() { respond?() }
}

@MainActor
final class CaptureWindows: CaptureInterface {
    private let viewfinder = ViewfinderController()
    private var prompt: NSPanel?
    private var message: NSPanel?
    private var hideMessage: Task<Void, Never>?

    func prepareForCapture() {
        clearMessage()
        closePrompt()
        // 隐藏设置和标准关于面板，保留状态栏图标。
        for window in NSApp.windows where window.isVisible && window.styleMask.contains(.titled) {
            window.orderOut(nil)
        }
    }

    func show(_ prompt: CapturePrompt, respond: @escaping (CapturePrompt.Response) -> Void) {
        closePrompt()
        clearMessage()
        let panel = Self.makePrompt(prompt, respond: respond)
        self.prompt = panel
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    static func makePrompt(_ prompt: CapturePrompt, respond: @escaping (CapturePrompt.Response) -> Void) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        panel.title = "截图"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        let content = prompt.content
        let title = NSTextField(labelWithString: content.title)
        title.font = .boldSystemFont(ofSize: 15)
        let detail = NSTextField(wrappingLabelWithString: content.detail)
        detail.preferredMaxLayoutWidth = 432
        detail.textColor = .secondaryLabelColor
        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.distribution = .gravityAreas
        buttons.spacing = 10
        for (label, choice) in content.buttons {
            let button = PromptButton(frame: .zero)
            button.title = label
            button.bezelStyle = .rounded
            button.target = button
            button.action = #selector(PromptButton.choose)
            button.respond = { respond(choice) }
            if choice == .cancel {
                button.keyEquivalent = "\u{1b}"
            } else if choice == content.buttons.last?.1 {
                button.keyEquivalent = "\r"
            }
            button.sizeToFit()
            buttons.addView(button, in: .trailing)
        }
        let stack = NSStackView(views: [title, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        panel.contentView = view
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            detail.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        panel.setContentSize(NSSize(width: 480, height: stack.fittingSize.height + 48))
        return panel
    }

    func closePrompt() {
        prompt?.orderOut(nil)
        prompt?.close()
        prompt = nil
    }

    func present(frames: FrozenFrames, onFinish: @escaping @MainActor (ViewfinderResult) -> Void) throws {
        try viewfinder.present(frames: frames, onFinish: onFinish)
    }

    func dismiss() { viewfinder.dismiss() }
    func waitForWriteOnDisplayChange() -> Bool { viewfinder.waitForWriteOnDisplayChange() }

    func showMessage(_ text: String) {
        clearMessage()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: 20, y: 12))
        let size = NSSize(width: label.frame.width + 40, height: label.frame.height + 24)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.cornerRadius = 12
        panel.contentView?.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        panel.contentView?.addSubview(label)
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .ignoresCycle]
        panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 72))
        message = panel
        panel.orderFrontRegardless()
        hideMessage = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            self?.clearMessage()
        }
    }

    private func clearMessage() {
        hideMessage?.cancel()
        hideMessage = nil
        message?.orderOut(nil)
        message?.close()
        message = nil
    }
}
