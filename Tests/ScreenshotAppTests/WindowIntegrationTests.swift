import AppKit
import Testing
@testable import ScreenshotApp

@MainActor
final class WindowFixture {
    let files: ExportFixture
    var layout: DisplayLayout
    var frames: FrozenFrames
    var results = [ViewfinderResult]()
    var output: ExportSession?
    var controller: ViewfinderController!
    let start = CGPoint(x: 30, y: 40)
    let end = CGPoint(x: 530, y: 330)
    let center = CGPoint(x: 280, y: 180)
    var window: ViewfinderWindow { controller.windows.first { $0.displayID == SampleDesktop.primary }! }

    init(twoScreens: Bool = false) throws {
        _ = NSApplication.shared
        files = try ExportFixture()
        layout = [SampleDesktop.primary: DisplayGeometry(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480), scale: 2, rotation: 0,
            colorProfile: nil, safeArea: CGRect(x: 0, y: 20, width: 640, height: 460)
        )]
        frames = [SampleDesktop.primary: try SyntheticFrame.make(width: 1280, height: 960).image]
        if twoScreens {
            layout[SampleDesktop.secondary] = DisplayGeometry(
                frame: CGRect(x: -480, y: 480, width: 480, height: 640), scale: 1, rotation: 90,
                colorProfile: nil, safeArea: CGRect(x: 0, y: 0, width: 480, height: 640)
            )
            frames[SampleDesktop.secondary] = try SyntheticFrame.make(width: 480, height: 640).image
        }
        controller = ViewfinderController(readLayout: { [unowned self] in layout }, makeExport: { [unowned self] in
            if let output { return output }
            return ExportSession(defaults: files.defaults, chooser: files.chooser, pasteboard: { [unowned self] in files.board })
        }, displayWindows: false, copyText: { [unowned self] value in
            files.board.clearContents()
            return files.board.setString(value, forType: .string)
        })
        try present()
    }

    func present() throws {
        try controller.present(frames: frames) { [weak self] result in self?.results.append(result) }
        #expect(controller.windows.allSatisfy { !$0.isVisible })
    }

    func cleanUp() {
        controller.dismiss()
        files.cleanUp()
    }

    func pointer(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1,
                 on target: ViewfinderWindow? = nil) throws {
        let target = target ?? window
        let event = try #require(NSEvent.mouseEvent(with: type, location: target.canvas.convert(point, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: target.windowNumber, context: nil,
            eventNumber: 1, clickCount: clicks, pressure: 1))
        target.sendEvent(event)
    }

    func drag(_ start: CGPoint, _ end: CGPoint, clicks: Int = 1) throws {
        try pointer(.leftMouseDown, start, clicks: clicks)
        if start != end { try pointer(.leftMouseDragged, end, clicks: clicks) }
        try pointer(.leftMouseUp, end, clicks: clicks)
    }

    func button(_ action: ToolbarAction) throws -> CGPoint {
        let toolbar = window.canvas.toolbar
        for group in [toolbar.bar, toolbar.panel] where !group.isHidden {
            for case let button as NSButton in group.subviews {
                let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window.canvas)
                if toolbar.action(at: point) == action { return point }
            }
        }
        throw TestIssue.noButton(action)
    }
    enum TestIssue: Error { case noButton(ToolbarAction) }

    func click(_ action: ToolbarAction) throws {
        let point = try button(action)
        try drag(point, point)
    }

    func expectStylePanel(_ tool: AnnotationTool, with option: ToolbarAction) throws {
        let toolbar = window.canvas.toolbar
        #expect(controller.editor.tool == tool)
        #expect(toolbar.panel.window === window)
        #expect(!toolbar.bar.isHidden && !toolbar.panel.isHiddenOrHasHiddenAncestor)
        #expect(window.safeArea.contains(toolbar.panel.frame))
        let point = try button(option)
        #expect(toolbar.panel.frame.contains(point))
    }

    @discardableResult
    func key(_ value: String, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: value, charactersIgnoringModifiers: value, isARepeat: repeatKey, keyCode: 0))
        return controller.key(event, mouseButtons: 0)
    }
}

@MainActor
struct WindowIntegrationTests {
    @Test func threeCompletionPathsAndFrozenCrop() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        for turn in 0 ..< 3 {
            if turn > 0 { try fixture.present() }
            try fixture.drag(fixture.end, fixture.start)
            #expect(fixture.controller.editor.selection?.label == "1000 × 580 px")
            switch turn {
            case 0: try fixture.click(.complete)
            case 1: try fixture.key("\r")
            default:
                try fixture.drag(fixture.center, fixture.center)
                try fixture.drag(fixture.center, fixture.center, clicks: 2)
            }
            try await waitUntil { fixture.results.count == turn + 1 }
            #expect(fixture.controller.windows.isEmpty)
            #expect(fixture.results.last == .imageCopied)
            let png = try #require(fixture.files.board.data(forType: .png))
            let image = try SyntheticFrame.decode(png)
            #expect(image.width == 1000 && image.height == 580)
            #expect(try SyntheticFrame.sample(image, 0, 0) == "#102030")
            #expect(try SyntheticFrame.sample(image, 999, 579) == "#102030")
        }
    }

    @Test func toolbarAndKeyPriorities() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try #require(fixture.controller)
        try fixture.pointer(.leftMouseDown, fixture.start)
        try fixture.key("c", .command)
        try fixture.key("\r")
        try fixture.key("s", .command)
        #expect(fixture.files.board.string(forType: .string) == "keep")
        #expect(fixture.files.chooser.respond == nil)
        try fixture.pointer(.leftMouseUp, fixture.end)
        try fixture.click(.choose(.rectangle))
        try fixture.click(.fill(true))
        try fixture.click(.ink(.green))
        try fixture.drag(fixture.center, CGPoint(x: 100, y: 70))
        try fixture.expectStylePanel(.rectangle, with: .fill(false))
        try fixture.click(.choose(.rectangle))
        #expect(controller.editor.tool == nil)
        #expect(fixture.window.canvas.toolbar.panel.isHidden)
        try fixture.click(.choose(.mosaic))
        try fixture.click(.mosaic(.blackout))
        try fixture.drag(CGPoint(x: 310, y: 140), CGPoint(x: 490, y: 300))
        try fixture.pointer(.leftMouseDown, fixture.center)
        try fixture.pointer(.leftMouseDragged, fixture.start)
        try fixture.key("\u{1b}")
        try fixture.pointer(.leftMouseUp, fixture.start)
        #expect(controller.editor.history.count == 2)
        try fixture.expectStylePanel(.mosaic, with: .mosaic(.brush))
        try fixture.key("\u{1b}")
        try fixture.key("\u{1b}", repeatKey: true)
        #expect(controller.editor.tool == nil)
        #expect(fixture.window.canvas.toolbar.panel.isHidden)
        try fixture.key("s", .command)
        let cancel = try #require(fixture.files.chooser.respond)
        cancel(.success(nil))
        #expect(controller.editor.history.count == 2)
        try fixture.key("c", .command)
        try await waitUntil { !fixture.results.isEmpty }
        let png = try #require(fixture.files.board.data(forType: .png))
        let image = try SyntheticFrame.decode(png)
        #expect(try SyntheticFrame.sample(image, 200, 100) == "#34C759")
        #expect(try SyntheticFrame.sample(image, 700, 400) == "#000000")
    }

    @Test func textCompositionAndIndependentUndo() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try #require(fixture.controller)
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.pen))
        try fixture.drag(fixture.center, fixture.center)
        try fixture.click(.choose(.text))
        let location = CGPoint(x: 505, y: 315)
        try fixture.drag(location, location)
        let text = try #require(controller.text)
        #expect(fixture.window.firstResponder === text.view)
        #expect(text.viewport.frame.maxX <= fixture.end.x)
        #expect(text.viewport.frame.maxY <= fixture.end.y)
        text.view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(text.view.hasMarkedText())
        #expect(try !fixture.key("\r"))
        #expect(try !fixture.key("\u{1b}"))
        try fixture.click(.complete)
        #expect(controller.text === text)
        #expect(!text.view.hasMarkedText())
        #expect(fixture.results.isEmpty)
        text.view.selectAll(nil)
        text.view.insertText("你好", replacementRange: text.view.selectedRange())
        try fixture.key("\r", .shift)
        text.view.insertText("世界", replacementRange: text.view.selectedRange())
        #expect(text.view.string == "你好\n世界")
        try fixture.key("c", .command)
        #expect(fixture.files.board.string(forType: .string) == "keep")
        text.view.setSelectedRange(NSRange(location: 0, length: 2))
        try fixture.key("c", .command)
        #expect(fixture.files.board.string(forType: .string) == "你好")
        try fixture.click(.fontSize(28))
        try fixture.click(.ink(.blue))
        try fixture.key("\r")
        #expect(controller.text == nil)
        try fixture.expectStylePanel(.text, with: .fontSize(14))
        #expect(controller.editor.history.count == 2)
        try fixture.key("\r", repeatKey: true)
        #expect(fixture.results.isEmpty)
        let glyph = try #require(controller.editor.history.last)
        if case .text(let image, let rect) = glyph.content {
            #expect(rect.maxY <= 660)
            #expect(rect.height > 60)
            let data = try #require(image.dataProvider?.data) as Data
            #expect(data.contains(255))
            #expect(data.contains(0))
        } else { Issue.record("Missing text") }
        try fixture.key("z", .command)
        #expect(controller.editor.history.count == 1)
        try fixture.click(.fontSize(14))
        try fixture.drag(location, location)
        let draft = try #require(controller.text)
        #expect(draft.view.font?.pointSize == 14)
        draft.view.insertText("测试", replacementRange: draft.view.selectedRange())
        try fixture.key("z", .command)
        #expect(draft.view.string.isEmpty)
        #expect(controller.editor.history.count == 1)
        try fixture.key("\u{1b}")
        #expect(controller.text == nil && controller.editor.tool == nil)
        #expect(fixture.window.canvas.toolbar.panel.isHidden)
        try fixture.click(.cancel)
        #expect(fixture.results == [.cancelled])
        #expect(fixture.files.board.string(forType: .string) == "你好")
    }

    @Test func overflowBlocksSwitchAndSaveButCancelAlwaysWorks() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.text))
        try fixture.drag(fixture.center, fixture.center)
        let draft = try #require(fixture.controller.text)
        draft.view.insertText(String(repeating: "自动换行与高度测试", count: 100), replacementRange: draft.view.selectedRange())
        try fixture.click(.choose(.arrow))
        try fixture.key("s", .command)
        #expect(fixture.controller.text === draft)
        try fixture.expectStylePanel(.text, with: .fontSize(14))
        #expect(fixture.files.chooser.respond == nil)
        #expect(fixture.controller.editor.history.isEmpty)
        try fixture.click(.cancel)
        #expect(fixture.results == [.cancelled])
    }

    @Test func mixedDisplaysAndPanelInvalidation() throws {
        let fixture = try WindowFixture(twoScreens: true)
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        let secondary = try #require(fixture.controller.windows.first { $0.displayID == SampleDesktop.secondary })
        try fixture.pointer(.leftMouseDown, fixture.start, on: secondary)
        try fixture.pointer(.leftMouseUp, CGPoint(x: 800, y: 280), on: secondary)
        #expect(fixture.controller.editor.selection?.label == "450 × 240 px")
        #expect(fixture.controller.editor.selection?.displayID == SampleDesktop.secondary)
        try fixture.key("s", .command)
        let late = try #require(fixture.files.chooser.respond)
        fixture.layout.removeValue(forKey: SampleDesktop.secondary)
        fixture.controller.refreshSafeAreas()
        late(.success(try SaveDestination(fixture.files.url)))
        #expect(fixture.results == [.displayChanged])
        #expect(fixture.controller.windows.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.files.url.path))
    }

    @Test func layoutFitsCornersAndFullDisplay() throws {
        for area in [CGRect(x: 0, y: 32, width: 1440, height: 868), CGRect(x: 8, y: 8, width: 300, height: 180)] {
            for rect in [area, CGRect(origin: area.origin, size: CGSize(width: 1, height: 1)),
                         CGRect(x: area.maxX - 2, y: area.maxY - 2, width: 2, height: 2)] {
                for pinned in [nil, CGPoint(x: -50, y: 5000), .zero] {
                    let layout = ToolbarLayout(selection: rect, safeArea: area, panelHeight: 82, pinned: pinned)
                    let panel = try #require(layout.panel)
                    #expect(area.contains(layout.bar))
                    #expect(area.contains(panel))
                    #expect(!layout.bar.intersects(panel))
                }
            }
        }
    }

    @Test func firstDragRevealsCropBeforeMouseUpAndThenShowsToolbar() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let canvas = fixture.window.canvas
        try fixture.pointer(.leftMouseDown, fixture.start)
        try fixture.pointer(.leftMouseDragged, fixture.end)
        #expect(fixture.controller.editor.selection == nil)
        #expect(fixture.controller.editor.visibleSelection?.label == "1000 × 580 px")
        #expect(canvas.toolbar.bar.isHidden)

        // 排除跟随真实鼠标的放大镜，比较同一底色在框内、框外的绘制结果。
        canvas.hideSample()
        let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        let frame = try ViewfinderFrame(#require(bitmap.cgImage))
        let outside = CGPoint(x: 600, y: fixture.center.y)
        #expect(frame.sample(at: fixture.center, in: canvas.bounds.size).hex !=
                frame.sample(at: outside, in: canvas.bounds.size).hex)

        try fixture.pointer(.leftMouseUp, fixture.end)
        #expect(fixture.controller.editor.selection?.label == "1000 × 580 px")
        #expect(!canvas.toolbar.bar.isHidden)
    }

    @Test(arguments: AnnotationTool.allCases.filter { $0 != .text })
    func drawingKeepsStyleControlsAvailable(_ tool: AnnotationTool) throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try #require(fixture.controller)
        let toolbar = fixture.window.canvas.toolbar
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(tool))
        let option: ToolbarAction = tool == .mosaic ? .mosaic(.box) : .lineWidth(6)
        let end = CGPoint(x: 110, y: 90)
        for stroke in 1 ... 2 {
            try fixture.pointer(.leftMouseDown, fixture.center)
            try fixture.expectStylePanel(tool, with: option)
            try fixture.pointer(.leftMouseDragged, end)
            try fixture.expectStylePanel(tool, with: option)
            try fixture.pointer(.leftMouseUp, end)
            try fixture.expectStylePanel(tool, with: option)
            #expect(controller.editor.history.count == stroke)
            if stroke == 1 { try fixture.click(option) }
        }
        let styles = controller.editor.history.compactMap { annotation -> ToolStyle? in
            guard case .stroke(_, _, let style, _) = annotation.content else { return nil }
            return style
        }
        let changed = tool == .mosaic ? ToolStyle(mosaic: .box) : ToolStyle(lineWidth: 6)
        #expect(styles == [ToolStyle(), changed])
        try fixture.click(.undo)
        try fixture.expectStylePanel(tool, with: option)
        try fixture.key("z", .command)
        try fixture.expectStylePanel(tool, with: option)
        #expect(controller.editor.history.isEmpty)

        let oldOption = try fixture.button(option)
        try fixture.click(.choose(tool))
        #expect(controller.editor.tool == nil && toolbar.panel.isHidden)
        #expect(toolbar.action(at: oldOption) == nil)
        try fixture.click(.choose(tool))
        try fixture.expectStylePanel(tool, with: option)
        #expect(controller.editor.style == changed)
    }

    @Test func textPanelStaysOpenUntilTextIconIsClickedAgain() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try #require(fixture.controller)
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.text))
        try fixture.drag(fixture.center, fixture.center)
        try fixture.key("\r")
        #expect(controller.text == nil && controller.editor.history.isEmpty)
        try fixture.expectStylePanel(.text, with: .fontSize(28))
        try fixture.click(.fontSize(28))
        try fixture.drag(fixture.center, fixture.center)
        let first = try #require(controller.text)
        first.view.insertText("第一段", replacementRange: first.view.selectedRange())
        try fixture.click(.save)
        let cancel = try #require(fixture.files.chooser.respond)
        cancel(.success(nil))
        #expect(controller.text == nil && controller.editor.history.count == 1)
        try fixture.expectStylePanel(.text, with: .ink(.blue))
        try fixture.drag(fixture.center, fixture.center)
        let second = try #require(controller.text)
        second.view.insertText("第二段", replacementRange: second.view.selectedRange())
        try fixture.click(.choose(.text))
        #expect(controller.text == nil && controller.editor.history.count == 2)
        #expect(controller.editor.tool == nil && fixture.window.canvas.toolbar.panel.isHidden)
        #expect(fixture.results.isEmpty)
    }

    @Test func resizeRestoresStylePanelAfterReleaseOrCancellation() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let toolbar = fixture.window.canvas.toolbar
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.arrow))
        let newCorner = CGPoint(x: 70, y: 90)
        for cancel in [true, false] {
            try fixture.pointer(.leftMouseDown, fixture.start)
            try fixture.pointer(.leftMouseDragged, newCorner)
            #expect(toolbar.bar.isHidden && toolbar.panel.isHidden)
            if cancel { try fixture.key("\u{1b}") }
            try fixture.pointer(.leftMouseUp, newCorner)
            let expected = cancel ? fixture.start : newCorner
            #expect(fixture.controller.editor.selection?.rect.origin == fixture.window.canvas.mapping.pixels(expected))
            try fixture.expectStylePanel(.arrow, with: .lineWidth(2))
        }
        let lineWidth = try fixture.button(.lineWidth(2))
        try fixture.drag(fixture.center, lineWidth)
        #expect(fixture.controller.editor.history.count == 1)
        #expect(fixture.controller.editor.style.lineWidth == ToolStyle().lineWidth)
        try fixture.click(.lineWidth(2))
        #expect(fixture.controller.editor.style.lineWidth == 2)
    }
}
