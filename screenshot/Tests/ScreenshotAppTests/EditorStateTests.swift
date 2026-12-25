import CoreGraphics
import Testing
@testable import ScreenshotApp

struct EditorStateTests {
    let retina = PixelMapping(canvas: CGSize(width: 500, height: 400), width: 1000, height: 800)
    let standard = PixelMapping(canvas: CGSize(width: 500, height: 400), width: 500, height: 400)
    let primary: CGDirectDisplayID = 1
    let secondary: CGDirectDisplayID = 2
    let start = CGPoint(x: 40, y: 60)
    let end = CGPoint(x: 340, y: 240)
    let center = CGPoint(x: 190, y: 150)

    func selected() -> EditorState {
        var state = EditorState()
        _ = state.begin(at: end, on: primary, mapping: retina)
        _ = state.end(at: start)
        return state
    }

    @Test func reverseFractionalAndInvalid() {
        let point = CGPoint(x: 2.1, y: 2.1)
        for finish in [point, CGPoint(x: 2.1, y: 6), CGPoint(x: 7, y: 2.1)] {
            #expect(retina.selection(from: point, to: finish) == nil)
        }
        let opposite = CGPoint(x: 8.1, y: 9.9)
        #expect(retina.selection(from: point, to: opposite) == CGRect(x: 2, y: 2, width: 7, height: 8))
        #expect(retina.selection(from: opposite, to: point) == retina.selection(from: point, to: opposite))
        #expect(selected().selection?.label == "600 × 360 px")
    }

    @Test func crossScreenReplacementIsTransactional() {
        var state = selected()
        let old = state.selection
        _ = state.begin(at: start, on: secondary, mapping: standard)
        _ = state.end(at: start)
        #expect(state.selection == old)
        _ = state.begin(at: start, on: secondary, mapping: standard)
        state.drag(to: end)
        #expect(state.visibleSelection?.label == "300 × 180 px")
        #expect(state.escape() == .none)
        _ = state.end(at: end)
        #expect(state.selection == old)
        _ = state.begin(at: start, on: secondary, mapping: standard)
        _ = state.end(at: CGPoint(x: 999, y: 999))
        #expect(state.selection == Selection(displayID: secondary, rect: CGRect(x: 40, y: 60, width: 460, height: 340)))
    }

    @Test(arguments: ResizeHandle.allCases)
    func resizeFromHandle(_ handle: ResizeHandle) throws {
        var state = selected()
        state.choose(.pen)
        let original = try #require(state.selection?.rect)
        let anchor = handle.center(in: retina.canvas(original))
        let opposite = CGPoint(x: center.x * 2 - anchor.x, y: center.y * 2 - anchor.y)
        _ = state.begin(at: anchor, on: primary, mapping: retina)
        state.drag(to: opposite)
        let rect = try #require(state.visibleSelection?.rect)
        #expect(rect.width == (anchor.x == center.x ? original.width : 1))
        #expect(rect.height == (anchor.y == center.y ? original.height : 1))
        #expect(rect.clamping(retina.pixels(opposite)) == retina.pixels(opposite))
        #expect(state.escape() == .none)
        _ = state.end(at: opposite)
        #expect(state.selection?.rect == original)
        #expect(state.tool == .pen)
        #expect(state.history.isEmpty)
    }

    @Test func moveClampAndDoubleClickOnlyOnBlank() {
        var state = selected()
        _ = state.begin(at: center, on: primary, mapping: retina)
        _ = state.end(at: CGPoint(x: 999, y: 999))
        #expect(state.selection?.rect == CGRect(x: 400, y: 440, width: 600, height: 360))
        for expected in [EditorState.Intent.none, .complete] {
            _ = state.begin(at: end, on: primary, mapping: retina, clickCount: 2)
            #expect(state.end(at: end) == expected)
        }
        let tiny = CGRect(x: 100, y: 100, width: 1, height: 1)
        #expect(ResizeHandle.hit(at: tiny.origin, in: tiny) == nil)
        for handle in ResizeHandle.allCases {
            #expect(ResizeHandle.hit(at: handle.center(in: tiny), in: tiny) == handle)
        }
    }

    @Test func gesturesAreOneStepAndCannotReframeHistory() {
        var state = selected()
        state.choose(.arrow)
        state.style.ink = .blue
        _ = state.begin(at: center, on: primary, mapping: retina)
        _ = state.end(at: center)
        #expect(state.history.isEmpty)
        _ = state.begin(at: center, on: primary, mapping: retina)
        _ = state.end(at: .zero)
        state.choose(.mosaic)
        #expect(state.style.ink == .red)
        _ = state.begin(at: center, on: primary, mapping: retina)
        for x in 100...200 { state.drag(to: CGPoint(x: x, y: 80)) }
        _ = state.end(at: center)
        _ = state.begin(at: center, on: primary, mapping: retina)
        state.undo()
        #expect(state.escape() == .none)
        _ = state.end(at: center)
        #expect(state.history.count == 2)
        state.choose(.arrow)
        #expect(state.style.ink == .blue)
        state.choose(.arrow)
        #expect(state.tool == nil)
        _ = state.begin(at: .zero, on: secondary, mapping: standard)
        _ = state.end(at: end)
        #expect(state.selection?.displayID == primary)
        state.undo()
        state.undo()
        #expect(state.history.isEmpty)
        #expect(state.selection == selected().selection)
    }
}
