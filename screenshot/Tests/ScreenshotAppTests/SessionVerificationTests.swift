import AppKit
import Testing
@testable import ScreenshotApp

@MainActor
struct SessionVerificationTests {
    @Test func offscreenControlsAndGlyphs() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.rectangle))
        try fixture.drag(CGPoint(x: 70, y: 74), CGPoint(x: 237, y: 136))
        try fixture.click(.choose(.arrow))
        try fixture.drag(CGPoint(x: 401, y: 217), CGPoint(x: 226, y: 147))
        try fixture.click(.choose(.text))
        let point = CGPoint(x: 91, y: 91)
        try fixture.drag(point, point)
        let draft = try #require(fixture.controller.text)
        draft.view.insertText("首版截图 Test", replacementRange: draft.view.selectedRange())
        try fixture.key("\r")
        try fixture.click(.choose(.mosaic))
        let canvas = fixture.window.canvas
        let state = fixture.controller.editor
        let selection = try #require(state.selection)
        try await waitUntil { !canvas.isRendering }
        let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage)
        let size = CGSize(width: image.width, height: image.height)
        let frame = try ViewfinderFrame(image)
        #expect(frame.sample(at: CGPoint(x: 80, y: 220), in: canvas.bounds.size).hex !=
                frame.sample(at: CGPoint(x: 20, y: 220), in: canvas.bounds.size).hex)
        #expect(size.width >= canvas.bounds.width)
        let flat = try await canvas.renderer.flatten(history: state.history, crop: selection.rect)
        let data = try PNGEncoder.encode(flat)
        let png = try SyntheticFrame.decode(data)
        let bytes = try #require(try ViewfinderFrame(png).image.dataProvider?.data) as Data
        let redText = (110 ..< 165).contains { y in
            (120 ..< 380).contains { x in bytes[(y * png.width + x) * 4 + 2] > 200 }
        }
        #expect(redText)
        if let directory = ProcessInfo.processInfo.environment["SCREENSHOT_TEST_ARTIFACTS"] {
            let root = URL(filePath: directory, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent("overlay.png"))
            try data.write(to: root.appendingPathComponent("crop.png"))
        }
    }

    @Test func movableBarAndTinySelection() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(.zero, CGPoint(x: 640, y: 480))
        try fixture.click(.choose(.mosaic))
        let canvas = fixture.window.canvas
        let original = canvas.toolbar.bar.frame
        try fixture.drag(CGPoint(x: original.minX + 10, y: original.midY), CGPoint(x: 40, y: 130))
        #expect(canvas.toolbar.bar.frame != original)
        #expect(fixture.window.safeArea.contains(canvas.toolbar.panel.frame))
        try fixture.click(.mosaic(.box))
        #expect(fixture.controller.editor.style.mosaic == .box)
        let moved = canvas.toolbar.bar.frame
        let target = CGPoint(x: 360, y: 250)
        try fixture.pointer(.leftMouseDown, CGPoint(x: moved.minX + 10, y: moved.midY))
        try fixture.pointer(.leftMouseDragged, target)
        #expect(canvas.toolbar.bar.frame != moved)
        try fixture.key("\u{1b}")
        try fixture.pointer(.leftMouseUp, target)
        #expect(canvas.toolbar.bar.frame == moved)
        try fixture.expectStylePanel(.mosaic, with: .mosaic(.brush))
        try fixture.key("\u{1b}")
        let corner = CGPoint(x: 640, y: 480)
        try fixture.drag(corner, .zero)
        #expect(fixture.controller.editor.selection?.label == "1 × 1 px")
        #expect(fixture.window.safeArea.contains(canvas.toolbar.bar.frame))
        _ = try fixture.button(.complete)
    }

    @Test func displayLostAfterWriteBeginsReportsOnlyActualResult() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        fixture.controller.dismiss()
        let output = ExportSession(defaults: fixture.files.defaults, chooser: fixture.files.chooser,
                                   pasteboard: { fixture.files.board }, write: { file in
            try await Task.sleep(for: .milliseconds(80))
            try file.commit()
        })
        fixture.output = output
        try fixture.present()
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.save)
        fixture.files.chooser.respond?(.success(try SaveDestination(fixture.files.url)))
        try await waitUntil { output.phase == .writing }
        fixture.layout = [:]
        #expect(fixture.controller.waitForWriteOnDisplayChange())
        fixture.controller.perform(.complete)
        fixture.controller.perform(.cancel)
        try await waitUntil { !fixture.results.isEmpty }
        #expect(fixture.results == [.saved])
        #expect(fixture.files.board.string(forType: .string) == "keep")
        #expect(try Data(contentsOf: fixture.files.url).count > 0)
    }

    @Test func repeatedCopyCancelAndSaveReleaseWindowGraph() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        for index in 0 ..< 60 {
            if index != 0 { try fixture.present() }
            let windowReleased = { [weak window = fixture.window] in window == nil }
            let rendererReleased = { [weak renderer = fixture.window.canvas.renderer] in renderer == nil }
            try fixture.drag(fixture.start, fixture.end)
            try fixture.click(.choose(.pen))
            try fixture.drag(fixture.center, fixture.center)
            switch index % 3 {
            case 0: try fixture.key("\r")
            case 1:
                try fixture.click(.choose(.text))
                try fixture.drag(fixture.center, fixture.center)
                try fixture.click(.cancel)
            default:
                try fixture.click(.save)
                fixture.files.chooser.respond?(.success(try SaveDestination(fixture.files.url)))
            }
            try await waitUntil { fixture.results.count == index + 1 }
            #expect(fixture.controller.windows.isEmpty)
            #expect(fixture.controller.editor.history.isEmpty)
            #expect(fixture.controller.editor.tool == nil)
            #expect(fixture.controller.text == nil)
            try await waitUntil { windowReleased() && rendererReleased() }
        }
        #expect(fixture.results.filter { $0 == .imageCopied }.count == 20)
        #expect(fixture.results.filter { $0 == .cancelled }.count == 20)
        #expect(fixture.results.filter { $0 == .saved }.count == 20)
    }

    @Test func cornerHandlesAndLabelsRemainReachable() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let canvas = fixture.window.canvas
        for x in [CGFloat.zero, 639.5] {
            for y in [CGFloat.zero, 479.5] {
                let start = CGPoint(x: x, y: y)
                let end = CGPoint(x: x + 0.5, y: y + 0.5)
                try fixture.drag(start, end)
                let rect = CGRect.spanning(start, end)
                #expect(fixture.controller.editor.selection?.label == "1 × 1 px")
                for handle in ResizeHandle.allCases {
                    let center = handle.center(in: rect, canvas: canvas.bounds)
                    #expect(canvas.bounds.contains(center))
                    #expect(ResizeHandle.hit(at: center, in: rect, canvas: canvas.bounds) == handle)
                    #expect(canvas.toolbar.action(at: center) == nil)
                }
                let label = canvas.labelFrame(for: rect, width: 80)
                #expect(fixture.window.safeArea.contains(label))
                #expect(!label.intersects(canvas.toolbar.bar.frame))
            }
        }
    }

    @Test func committedInkDoesNotCountAsBlankDoubleClick() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.pen))
        try fixture.drag(fixture.center, fixture.center)
        try fixture.key("\u{1b}")
        try fixture.drag(fixture.center, fixture.center)
        try fixture.drag(fixture.center, fixture.center, clicks: 2)
        try fixture.click(.undo)
        #expect(fixture.controller.editor.history.isEmpty)
        #expect(fixture.results.isEmpty)
    }

    @Test func textCanCommitBySwitchingOrClickingOutsideAndUndoIsLocal() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.text))
        try fixture.drag(fixture.center, fixture.center)
        let draft = try #require(fixture.controller.text)
        draft.view.insertText("草稿", replacementRange: draft.view.selectedRange())
        try fixture.click(.undo)
        #expect(draft.view.string.isEmpty)
        draft.view.insertText("提交", replacementRange: draft.view.selectedRange())
        try fixture.click(.choose(.ellipse))
        #expect(fixture.controller.editor.history.count == 1)
        try fixture.expectStylePanel(.ellipse, with: .fill(true))
        try fixture.click(.choose(.text))
        try fixture.drag(fixture.center, fixture.center)
        let next = try #require(fixture.controller.text)
        next.view.insertText("第二次", replacementRange: next.view.selectedRange())
        let selection = fixture.controller.editor.selection
        try fixture.drag(fixture.start, fixture.end)
        #expect(fixture.controller.editor.selection == selection)
        #expect(fixture.controller.editor.history.count == 2)
        #expect(fixture.controller.text == nil)
        try fixture.expectStylePanel(.text, with: .ink(.green))
        try fixture.click(.ink(.green))
        #expect(fixture.controller.editor.style.ink == .green)
        try fixture.click(.choose(.text))
        #expect(fixture.controller.editor.tool == nil && fixture.window.canvas.toolbar.panel.isHidden)
    }

    @Test func copyColorUsesCardTextAndEndsWithoutImage() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let color = try #require(fixture.window.canvas.displayedColor)
        try fixture.key("c", .command)
        #expect(fixture.results == [.colorCopied])
        #expect(fixture.files.board.string(forType: .string) == color)
        #expect(fixture.files.board.data(forType: .png) == nil)
    }

    @Test func saveFailureReturnsToSameSelectionAndCopyRetries() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        fixture.controller.dismiss()
        let output = ExportSession(defaults: fixture.files.defaults, chooser: fixture.files.chooser,
                                   pasteboard: { [unowned fixture] in fixture.files.board },
                                   write: { _ in throw CocoaError(.fileWriteNoPermission) })
        fixture.output = output
        try fixture.present()
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.mosaic))
        try fixture.click(.mosaic(.blackout))
        try fixture.drag(fixture.center, CGPoint(x: 335, y: 225))
        let before = fixture.controller.editor.selection
        try fixture.click(.save)
        fixture.files.chooser.respond?(.success(try SaveDestination(fixture.files.url)))
        try await waitUntil { output.phase == .idle }
        #expect(fixture.controller.editor.selection == before)
        #expect(fixture.controller.editor.history.count == 1)
        #expect(fixture.files.board.string(forType: .string) == "keep")
        #expect(!FileManager.default.fileExists(atPath: fixture.files.url.path))
        try fixture.click(.save)
        #expect(fixture.files.chooser.directory == nil)
        fixture.files.chooser.respond?(.success(nil))
        try fixture.key("\r")
        try await waitUntil { fixture.results == [.imageCopied] }
        let data = try #require(fixture.files.board.data(forType: .png))
        #expect(try SyntheticFrame.sample(SyntheticFrame.decode(data), 512, 292) == "#000000")
    }

    @Test func displayChangeDuringEncodingNeverCommitsOldPixels() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        fixture.controller.dismiss()
        let gate = EncodingGate()
        let output = ExportSession(defaults: fixture.files.defaults, chooser: fixture.files.chooser,
                                   pasteboard: { [unowned fixture] in fixture.files.board },
                                   encode: { image in
            await gate.pause()
            return try PNGEncoder.encode(image)
        })
        fixture.output = output
        try fixture.present()
        try fixture.drag(fixture.start, fixture.end)
        try fixture.key("s", .command)
        fixture.files.chooser.respond?(.success(try SaveDestination(fixture.files.url)))
        try await waitUntil { gate.waiting }
        let original = fixture.layout
        fixture.layout = [:]
        fixture.controller.refreshSafeAreas()
        #expect(fixture.results == [.displayChanged])
        fixture.layout = original
        fixture.output = nil
        try fixture.present()
        gate.resume()
        try await Task.sleep(for: .milliseconds(60))
        #expect(fixture.results.count == 1)
        #expect(!fixture.controller.windows.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.files.url.path))
        #expect(fixture.files.board.string(forType: .string) == "keep")
    }
}

@MainActor
private final class EncodingGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    func pause() async { await withCheckedContinuation { continuation = $0 } }
    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
