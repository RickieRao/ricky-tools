import AppKit

enum ViewfinderResult {
    case cancelled, colorCopied, imageCopied, saved, displayChanged, saveFailedAfterDisplayChange

    var message: String? {
        switch self {
        case .cancelled: nil
        case .colorCopied: "已复制色值"
        case .imageCopied: "已复制截图"
        case .saved: "已保存截图"
        case .displayChanged: "显示器设置已更改，请重新截图"
        case .saveFailedAfterDisplayChange: "未能保存截图，显示器设置已更改，请重新截图"
        }
    }
}

@MainActor
final class ViewfinderController: NSObject {
    private(set) var windows: [ViewfinderWindow] = []
    private var activeWindow: ViewfinderWindow?
    private var completion: (@MainActor (ViewfinderResult) -> Void)?
    private let copyText: (String) -> Bool
    private let readLayout: @MainActor () -> DisplayLayout
    private let makeExport: () -> ExportSession
    private let displayWindows: Bool
    private var layout = DisplayLayout()
    private(set) var editor = EditorState()
    private(set) var text: TextDraft?
    private var output: ExportSession?
    private var dragWindow: ViewfinderWindow?
    private var toolbarPress: (action: ToolbarAction, point: CGPoint, origin: CGPoint, pinned: CGPoint?)?
    private var ignoreRelease = false
    private var displayLostDuringWrite = false

    init(readLayout: @escaping @MainActor () -> DisplayLayout = DisplayGeometry.currentLayout,
         makeExport: @escaping () -> ExportSession = { ExportSession() },
         displayWindows: Bool = true,
         copyText: @escaping (String) -> Bool = { text in
             NSPasteboard.general.clearContents()
             return NSPasteboard.general.setString(text, forType: .string)
         }) {
        self.readLayout = readLayout
        self.makeExport = makeExport
        self.displayWindows = displayWindows
        self.copyText = copyText
    }

    private var selectedWindow: ViewfinderWindow? {
        windows.first { $0.displayID == editor.selection?.displayID }
    }

    func present(frames: FrozenFrames, onFinish: @escaping @MainActor (ViewfinderResult) -> Void) throws {
        guard completion == nil else { throw ViewfinderError.alreadyVisible }
        let layout = readLayout()
        guard !layout.isEmpty, layout.count == frames.count else { throw ViewfinderError.displayMismatch }
        let prepared = try layout.map { id, geometry in
            guard let image = frames[id], geometry.coversDesktop(width: image.width, height: image.height)
            else { throw ViewfinderError.displayMismatch }
            return (id, geometry, try ViewfinderFrame(image))
        }
        self.layout = layout
        completion = onFinish
        let export = makeExport()
        output = export
        export.validate = { [weak self, weak export] revision in
            guard let self, self.output === export, editor.revision == revision else { return false }
            return DisplayGeometry.hasSameMapping(self.layout, readLayout())
        }
        export.onResult = { [weak self, weak export] result in
            guard let self, self.output === export else { return }
            switch result {
            case .copied: finish(.imageCopied)
            case .saved: finish(.saved)
            case .displayChanged: finish(.displayChanged)
            case .returned(let message):
                if displayLostDuringWrite { finish(.saveFailedAfterDisplayChange); return }
                guard verifyLayout() else { return }
                showWindows()
                refresh()
                if let message { selectedWindow?.canvas.showError(message) }
            }
        }
        windows = prepared.map { id, geometry, frame in
            let window = ViewfinderWindow(displayID: id, geometry: geometry, frozen: frame)
            window.controller = self
            window.canvas.onPointerMove = { [weak self] in self?.updatePointer() }
            return window
        }
        NotificationCenter.default.addObserver(self, selector: #selector(applicationResignedActive),
            name: NSApplication.didResignActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshSafeAreas),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        showWindows()
        refresh()
    }

    private func showWindows() {
        guard displayWindows else { return }
        NSApp.activate()
        for window in windows { window.orderFrontRegardless() }
        selectedWindow?.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        guard completion != nil else { return }
        completion = nil
        output?.cancel()
        output = nil
        NotificationCenter.default.removeObserver(self)
        text?.close()
        text = nil
        activeWindow = nil
        dragWindow = nil
        toolbarPress = nil
        ignoreRelease = false
        displayLostDuringWrite = false
        layout.removeAll()
        editor = EditorState()
        for window in windows {
            window.controller = nil
            window.canvas.tearDown()
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        if displayWindows { NSCursor.arrow.set() }
    }

    func waitForWriteOnDisplayChange() -> Bool {
        guard output?.phase == .writing else { return false }
        displayLostDuringWrite = true
        for window in windows { window.orderOut(nil) }
        return true
    }

    @objc private func applicationResignedActive() {
        guard displayWindows, output?.phase != .choosing, output?.phase != .writing else { return }
        finish(.cancelled)
    }

    private func verifyLayout() -> Bool {
        guard DisplayGeometry.hasSameMapping(layout, readLayout()) else {
            if !waitForWriteOnDisplayChange() { finish(.displayChanged) }
            return false
        }
        return true
    }

    @objc func refreshSafeAreas() {
        guard verifyLayout() else { return }
        let current = readLayout()
        for window in windows {
            guard let geometry = current[window.displayID] else { return }
            window.safeArea = geometry.safeArea
        }
        refresh()
    }

    private func refresh() {
        for window in windows {
            window.canvas.update(state: editor, displayID: window.displayID, area: window.safeArea, textUndo: text?.canUndo)
        }
        updatePointer()
    }

    private func updatePointer() {
        guard output?.phase == .idle else { return }
        let global = NSEvent.mouseLocation
        guard let window = dragWindow ?? windows.first(where: { NSMouseInRect(global, $0.frame, false) })
                ?? activeWindow ?? windows.first else { return }
        let local = window.canvasPoint(global)
        let focus = dragWindow ?? selectedWindow ?? window
        if activeWindow !== focus {
            activeWindow = focus
            if displayWindows { focus.makeKeyAndOrderFront(nil) }
        }
        for other in windows where other !== window {
            other.canvas.hideSample()
            other.canvas.setBrush(nil)
        }
        let canvas = window.canvas
        if editor.selection == nil || editor.isSelecting {
            canvas.showSample(at: local, safeArea: window.safeArea, selecting: editor.isSelecting)
            if displayWindows { NSCursor.crosshair.set() }
            return
        }
        canvas.hideSample()
        guard let selection = editor.selection, selection.displayID == window.displayID else {
            if displayWindows { NSCursor.crosshair.set() }
            return
        }
        let rect = canvas.mapping.canvas(selection.rect)
        var cursor = NSCursor.crosshair
        var brush: CGRect?
        if let action = canvas.toolbar.action(at: local) {
            cursor = action == .moveBar ? .openHand : .pointingHand
        } else if text?.viewport.frame.contains(local) == true {
            cursor = .iBeam
        } else if let handle = ResizeHandle.hit(at: local, in: rect, canvas: canvas.bounds) {
            cursor = handle.cursor
        } else if rect.contains(local) {
            if editor.tool == nil { cursor = editor.isDragging ? .closedHand : .openHand }
            if editor.tool == .mosaic, editor.style.mosaic == .brush {
                let radius = editor.style.diameter / 2
                brush = CGRect(origin: local, size: .zero).insetBy(dx: -radius, dy: -radius)
            }
        }
        canvas.setBrush(brush)
        if displayWindows { cursor.set() }
    }

    private func render() {
        selectedWindow?.canvas.render(history: editor.history, draft: editor.draft)
    }

    private func finish(_ result: ViewfinderResult) {
        let callback = completion
        dismiss()
        callback?(result)
    }
}

extension ViewfinderController {
    /// Keep the same owner until mouse-up, even when the pointer crosses a display boundary.
    func pointer(_ event: NSEvent, in source: ViewfinderWindow) -> Bool {
        guard output?.phase == .idle else { return true }
        let global = source.convertPoint(toScreen: event.locationInWindow)
        let window = dragWindow ?? source
        let point = window.canvasPoint(global)
        let canvas = window.canvas
        let toolbar = canvas.toolbar
        switch event.type {
        case .leftMouseDown:
            ignoreRelease = false
            if let action = toolbar.action(at: point) {
                toolbarPress = (action, point, toolbar.bar.frame.origin, toolbar.pinned)
                dragWindow = window
                return true
            }
            if let text {
                if window === selectedWindow, text.viewport.frame.contains(point) { return false }
                _ = submitText()
                ignoreRelease = true
                return true
            }
            let intent = editor.begin(at: point, on: window.displayID, mapping: canvas.mapping,
                                      clickCount: event.clickCount)
            if intent == .editText {
                beginText(at: point, in: window)
                ignoreRelease = true
            } else if editor.isDragging {
                dragWindow = window
                if displayWindows { window.makeKeyAndOrderFront(nil) }
                if !editor.isAdjusting { render() }
            } else {
                ignoreRelease = true
            }
        case .leftMouseDragged, .leftMouseUp:
            let released = event.type == .leftMouseUp
            if ignoreRelease {
                if released { ignoreRelease = false }
                return true
            }
            if let press = toolbarPress {
                if press.action == .moveBar {
                    toolbar.pinned = CGPoint(x: press.origin.x + point.x - press.point.x,
                                             y: press.origin.y + point.y - press.point.y)
                    refresh()
                }
                if released {
                    toolbarPress = nil
                    dragWindow = nil
                    if toolbar.action(at: point) == press.action { perform(press.action) }
                }
                return true
            }
            guard editor.isDragging else { return text == nil }
            let drawing = !editor.isAdjusting
            if released {
                dragWindow = nil
                let previous = editor.selection
                let intent = editor.end(at: point)
                if previous != editor.selection { toolbar.pinned = nil }
                if intent == .complete { export(save: false); return true }
            } else {
                editor.drag(to: point)
            }
            if drawing { render() }
        default: return false
        }
        refresh()
        return true
    }

    func key(_ event: NSEvent, mouseButtons: Int = NSEvent.pressedMouseButtons) -> Bool {
        guard event.type == .keyDown else { return false }
        if output?.phase == .preparing, event.charactersIgnoringModifiers == "\u{1b}", !event.isARepeat {
            finish(.cancelled)
            return true
        }
        guard output?.phase == .idle else { return true }
        let characters = event.charactersIgnoringModifiers?.lowercased()
        let modifiers = event.modifierFlags.intersection(CaptureShortcut.supportedModifiers)
        if toolbarPress != nil || editor.isDragging {
            if characters == "\u{1b}", !event.isARepeat {
                if let press = toolbarPress {
                    dragWindow?.canvas.toolbar.pinned = press.pinned
                    toolbarPress = nil
                } else {
                    let drawing = !editor.isAdjusting
                    _ = editor.escape()
                    if drawing { render() }
                }
                dragWindow = nil
                ignoreRelease = true
                refresh()
            }
            return true
        }
        if let text {
            let enter = characters == "\r" || characters == "\u{3}"
            if enter || characters == "\u{1b}" {
                if event.isARepeat { return true }
                if text.view.hasMarkedText() { return false }
                if !enter {
                    editor.choose(nil)
                    closeTextDraft()
                } else if modifiers == .shift {
                    text.view.insertNewline(nil)
                } else if modifiers.isEmpty {
                    _ = submitText()
                }
                return true
            }
            guard modifiers == .command else { return false }
            switch characters {
            case "c":
                let range = text.view.selectedRange()
                if range.length > 0 { _ = copyText((text.view.string as NSString).substring(with: range)) }
            case "z": if !event.isARepeat { text.undo() }
            case "s": if !event.isARepeat, mouseButtons == 0 { perform(.save) }
            case "a": text.view.selectAll(nil)
            case "x": text.view.cut(nil)
            case "v": text.view.pasteAsPlainText(nil)
            default: return false
            }
            return true
        }
        guard let command = ViewfinderCommand(event: event, mouseButtons: mouseButtons,
                                              selected: editor.selection != nil) else {
            return !modifiers.contains(.command) || ["c", "s", "z"].contains(characters ?? "")
        }
        switch command {
        case .cancel:
            if editor.escape() == .cancelSession { finish(.cancelled) } else { refresh() }
        case .copyColor:
            guard let canvas = activeWindow?.canvas, let value = canvas.displayedColor, verifyLayout() else { return true }
            if copyText(value) { finish(.colorCopied) } else { canvas.showCopyFailure() }
        case .copyImage: perform(.complete)
        case .save: perform(.save)
        case .undo: perform(.undo)
        }
        return true
    }

    func perform(_ action: ToolbarAction) {
        guard output?.phase == .idle, !editor.isDragging, toolbarPress == nil else { return }
        switch action {
        case .cancel:
            finish(.cancelled)
            return
        case .save, .complete:
            guard submitText() else { return }
            export(save: action == .save)
            return
        case .choose(let tool):
            guard submitText() else { return }
            editor.choose(tool)
        case .undo:
            if let text { text.undo() }
            else { editor.undo(); render() }
        case .moveBar: break
        default:
            if text?.endComposition() == true { return }
            action.apply(to: &editor.style)
            text?.apply(editor.style)
        }
        refresh()
    }

    private func export(save: Bool) {
        guard let selection = editor.selection, let window = selectedWindow, verifyLayout() else { return }
        let snapshot = ExportSnapshot(renderer: window.canvas.renderer, selection: selection,
                                      history: editor.history, revision: editor.revision)
        if save {
            for window in windows { window.orderOut(nil) }
            if displayWindows { NSCursor.arrow.set() }
        }
        output?.start(snapshot, save: save)
    }

    private func beginText(at point: CGPoint, in window: ViewfinderWindow) {
        guard let selection = editor.selection else { return }
        let draft = TextDraft(at: point, selection: selection.rect, mapping: window.canvas.mapping, style: editor.style)
        text = draft
        draft.onChange = { [weak self] in self?.refresh() }
        window.canvas.addSubview(draft.viewport, positioned: .below, relativeTo: window.canvas.toolbar.bar)
        window.makeFirstResponder(draft.view)
    }

    private func closeTextDraft() {
        text?.close()
        text = nil
        selectedWindow?.makeFirstResponder(nil)
        refresh()
    }

    private func submitText() -> Bool {
        guard let text else { return true }
        guard !text.endComposition() else { return false }
        do {
            if let annotation = try text.annotation() {
                editor.commit(annotation)
                render()
            }
            closeTextDraft()
            return true
        } catch {
            let reason = error is TextDraft.Problem ? "文字超出选区，请缩小字号或减少内容" : "无法生成文字，请重试"
            selectedWindow?.canvas.showError(reason)
            return false
        }
    }
}

private extension ResizeHandle {
    @MainActor var cursor: NSCursor {
        switch self {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .bottomRight: return Self.descending
        case .topRight, .bottomLeft: return Self.ascending
        }
    }

    @MainActor static let descending = diagonal(rising: false)
    @MainActor static let ascending = diagonal(rising: true)

    @MainActor private static func diagonal(rising: Bool) -> NSCursor {
        let image = NSImage(size: CGSize(width: 20, height: 20), flipped: false) { _ in
            let path = NSBezierPath()
            path.move(to: CGPoint(x: 3, y: 3))
            path.line(to: CGPoint(x: 17, y: 17))
            path.move(to: CGPoint(x: 3, y: 9))
            path.line(to: CGPoint(x: 3, y: 3))
            path.line(to: CGPoint(x: 9, y: 3))
            path.move(to: CGPoint(x: 11, y: 17))
            path.line(to: CGPoint(x: 17, y: 17))
            path.line(to: CGPoint(x: 17, y: 11))
            if !rising {
                path.transform(using: AffineTransform(m11: 1, m12: 0, m21: 0, m22: -1, tX: 0, tY: 20))
            }
            path.lineJoinStyle = .round
            NSColor.white.setStroke()
            path.lineWidth = 3.5
            path.stroke()
            NSColor.black.setStroke()
            path.lineWidth = 1.7
            path.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 10, y: 10))
    }
}
