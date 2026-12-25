import CoreGraphics

/// Only mouse-up mutates the committed selection or history. Cancelling drops a draft.
struct EditorState {
    enum Intent: Equatable { case none, editText, complete, cancelSession }

    private struct Gesture {
        enum Action {
            case select
            case move(CGRect, doubleClick: Bool)
            case resize(CGRect, ResizeHandle)
            case draw
        }
        let action: Action
        let displayID: CGDirectDisplayID
        let mapping: PixelMapping
        let anchor: CGPoint
        var selection: Selection?
        var stroke: StrokeDraft?
        var dragged = false
    }

    private var gesture: Gesture?
    private var lastBlankClick: Selection?
    private var styles = [AnnotationTool: ToolStyle]()
    private(set) var selection: Selection?
    private(set) var history = [Annotation]()
    private(set) var tool: AnnotationTool?
    private(set) var revision: UInt64 = 0

    var style: ToolStyle {
        get { tool.flatMap { styles[$0] } ?? ToolStyle() }
        set { if let tool { styles[tool] = newValue } }
    }

    var visibleSelection: Selection? { gesture?.selection ?? selection }
    var draft: Annotation? { gesture?.stroke?.annotation }
    var isDragging: Bool { gesture != nil }
    var isAdjusting: Bool { isDragging && gesture?.stroke == nil }
    var isSelecting: Bool { if case .select = gesture?.action { return true }; return false }

    mutating func choose(_ next: AnnotationTool?) {
        guard selection != nil, gesture == nil else { return }
        lastBlankClick = nil
        tool = next == tool ? nil : next
    }

    mutating func begin(at point: CGPoint, on displayID: CGDirectDisplayID, mapping: PixelMapping,
                        clickCount: Int = 1) -> Intent {
        guard gesture == nil else { return .none }
        let anchor = mapping.pixels(point)
        let previousClick = lastBlankClick
        lastBlankClick = nil
        var start = Gesture(action: .select, displayID: displayID, mapping: mapping, anchor: anchor)
        if let selection, selection.displayID == displayID {
            let rect = selection.rect
            if let handle = ResizeHandle.hit(at: point, in: mapping.canvas(rect), canvas: mapping.canvas(mapping.bounds)) {
                start = Gesture(action: .resize(rect, handle), displayID: displayID, mapping: mapping,
                                anchor: anchor)
            } else if rect.contains(anchor) {
                if let tool {
                    if tool == .text { return .editText }
                    start = Gesture(action: .draw, displayID: displayID, mapping: mapping,
                                    anchor: anchor,
                                    stroke: StrokeDraft(tool: tool, style: style, clip: rect,
                                                        scale: mapping.scaleX, points: [anchor]))
                } else {
                    let doubleClick = clickCount == 2 && previousClick == selection
                    start = Gesture(action: .move(rect, doubleClick: doubleClick), displayID: displayID,
                                    mapping: mapping, anchor: anchor)
                }
            }
        }
        if case .select = start.action, tool != nil || !history.isEmpty { return .none }
        gesture = start
        return .none
    }

    mutating func drag(to point: CGPoint) {
        guard let gesture else { return }
        let end = gesture.mapping.pixels(point)
        let offset = CGPoint(x: (end.x - gesture.anchor.x).rounded(), y: (end.y - gesture.anchor.y).rounded())
        if offset != .zero { self.gesture?.dragged = true }
        let screen = gesture.mapping.bounds
        let next: CGRect?
        switch gesture.action {
        case .select:
            next = gesture.mapping.selection(from: gesture.anchor, to: end)
        case .move(let original, _):
            let x = min(max(0, original.minX + offset.x), screen.width - original.width)
            let y = min(max(0, original.minY + offset.y), screen.height - original.height)
            next = CGRect(origin: CGPoint(x: x, y: y), size: original.size)
        case .resize(let original, let handle):
            next = handle.resize(original, by: offset, within: screen)
        case .draw:
            self.gesture?.stroke?.update(end)
            return
        }
        self.gesture?.selection = next.map { Selection(displayID: gesture.displayID, rect: $0) }
    }

    mutating func end(at point: CGPoint) -> Intent {
        drag(to: point)
        guard let gesture else { return .none }
        self.gesture = nil
        if let next = gesture.selection, selection != next {
            selection = next
            revision += 1
        }
        if let annotation = gesture.stroke?.annotation { commit(annotation) }
        if case .move(_, let doubleClick) = gesture.action, !gesture.dragged,
           !history.contains(where: { $0.covers(gesture.anchor) }) {
            if doubleClick { return .complete }
            lastBlankClick = selection
        }
        return .none
    }

    mutating func escape() -> Intent {
        lastBlankClick = nil
        if gesture != nil {
            gesture = nil
        } else if tool != nil {
            choose(nil)
        } else {
            return .cancelSession
        }
        return .none
    }

    mutating func commit(_ annotation: Annotation) {
        guard !isDragging, annotation.clip == selection?.rect else { return }
        history.append(annotation)
        revision += 1
    }

    mutating func undo() {
        guard !isDragging, history.popLast() != nil else { return }
        lastBlankClick = nil
        revision += 1
    }
}
