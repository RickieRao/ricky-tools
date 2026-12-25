import AppKit
import Testing
@testable import ScreenshotApp

@MainActor
struct TextDraftTests {
    @Test(arguments: ["", "文字", "第一行\n第二行"])
    func clickingBlankSpaceOnTheSameLineEndsEditing(_ contents: String) throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.text))
        try fixture.drag(fixture.center, fixture.center)
        let controller = try #require(fixture.controller)
        let draft = try #require(controller.text)
        if !contents.isEmpty {
            draft.view.insertText(contents, replacementRange: draft.view.selectedRange())
        }

        // A click inside the outline goes to NSTextView for normal caret positioning.
        let window = fixture.window
        let inside = CGPoint(x: 285, y: 190)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown,
            location: window.canvas.convert(inside, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        #expect(!controller.pointer(down, in: window))
        #expect(window.firstResponder === draft.view)

        let selection = controller.editor.selection
        let blank = CGPoint(x: 420, y: 190)
        try #require(!draft.viewport.frame.contains(blank))
        try fixture.drag(blank, blank)
        #expect(controller.text == nil)
        #expect(draft.viewport.superview == nil)
        #expect(window.firstResponder !== draft.view)
        #expect(controller.editor.selection == selection)
        #expect(controller.editor.history.count == (contents.isEmpty ? 0 : 1))
        #expect(controller.editor.tool == .text)
        try fixture.drag(blank, blank)
        #expect(controller.text != nil)
    }

    @Test func frameTracksCompositionWrappingAndDeletionNearCorner() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.text))
        let point = CGPoint(x: 505, y: 315)
        try fixture.drag(point, point)
        let draft = try #require(fixture.controller.text)
        let initial = draft.viewport.frame
        let selection = CGRect.spanning(fixture.start, fixture.end)
        #expect(initial.contains(point))
        #expect(initial.width < 50)
        let input = "pinyinceshi"
        draft.view.setMarkedText(input, selectedRange: NSRange(location: input.utf16.count, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(draft.viewport.frame.width > initial.width)
        #expect(selection.contains(draft.viewport.frame))
        let blank = CGPoint(x: 300, y: 315)
        try fixture.drag(blank, blank)
        #expect(fixture.controller.text === draft)
        #expect(!draft.view.hasMarkedText())
        draft.view.selectAll(nil)
        draft.view.insertText("截图上面添加文字", replacementRange: draft.view.selectedRange())
        #expect(draft.viewport.frame.height > initial.height)
        #expect(selection.contains(draft.viewport.frame))
        try fixture.click(.fontSize(28))
        #expect(selection.contains(draft.viewport.frame))
        draft.view.selectAll(nil)
        draft.view.deleteBackward(nil)
        try fixture.click(.fontSize(20))
        #expect(draft.viewport.frame == initial)
    }

    @Test func whiteDashesAreOnlyInTheEditor() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.text))
        try fixture.drag(fixture.center, fixture.center)
        let draft = try #require(fixture.controller.text)
        let canvas = fixture.window.canvas
        func checkOutline() throws {
            let rect = draft.viewport.frame
            let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: rect))
            canvas.cacheDisplay(in: rect, to: bitmap)
            let preview = try ViewfinderFrame(#require(bitmap.cgImage))
            let top = (0 ..< Int(rect.width)).map { column in
                preview.sample(at: CGPoint(x: column, y: 0), in: rect.size).hex == "#FFFFFF"
            }
            let transitions = zip(top, top.dropFirst()).filter { $0 != $1 }
            #expect(transitions.count >= 4)
        }
        try checkOutline()
        draft.view.insertText("文字标注", replacementRange: draft.view.selectedRange())
        try checkOutline()
        let outline = draft.viewport.frame
        #expect(draft.view.convert(draft.view.textContainerOrigin, to: canvas) == fixture.center)
        try fixture.click(.complete)
        try await waitUntil { !fixture.results.isEmpty }
        let data = try #require(fixture.files.board.data(forType: .png))
        let png = try ViewfinderFrame(SyntheticFrame.decode(data))
        let crop = CGRect.spanning(fixture.start, fixture.end)
        let top = (0 ..< Int(outline.width)).map { column in
            let point = CGPoint(x: outline.minX - crop.minX + CGFloat(column), y: outline.minY - crop.minY)
            return png.sample(at: point, in: crop.size).hex
        }
        #expect(Set(top) == ["#102030"])
    }
}
