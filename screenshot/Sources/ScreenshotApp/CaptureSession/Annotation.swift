import CoreGraphics
import Foundation

enum AnnotationTool: String, CaseIterable {
    case rectangle = "矩形", ellipse = "椭圆", arrow = "箭头", pen = "画笔", mosaic = "马赛克", text = "文字"
}

enum Ink: String, CaseIterable {
    case blue = "蓝", green = "绿", yellow = "黄", charcoal = "深灰", white = "白", red = "红"

    var color: CGColor {
        let rgb: Int = switch self {
        case .blue: 0x007AFF
        case .green: 0x34C759
        case .yellow: 0xFFCC00
        case .charcoal: 0x333336
        case .white: 0xFFFFFF
        case .red: 0xFF3B30
        }
        func channel(_ shift: Int) -> CGFloat { CGFloat((rgb >> shift) & 255) / 255 }
        return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
    }
}

enum MosaicMode: String, CaseIterable {
    case brush = "涂抹马赛克", box = "框选马赛克", blackout = "实心遮挡"
}

struct ToolStyle: Equatable {
    static let lineWidths: [CGFloat] = [2, 4, 6]
    static let diameters: [CGFloat] = [12, 24, 36]
    static let fontSizes: [CGFloat] = [14, 20, 28]

    var ink = Ink.red
    var lineWidth: CGFloat = 4
    var filled = false
    var mosaic = MosaicMode.brush
    var diameter: CGFloat = 24
    var fontSize: CGFloat = 20
}

struct Annotation: Sendable {
    enum Content: Sendable {
        case stroke(AnnotationTool, [CGPoint], ToolStyle, scale: CGFloat)
        case text(CGImage, CGRect)
    }

    let id = UUID()
    let clip: CGRect
    let content: Content

    var isArrow: Bool {
        if case .stroke(.arrow, _, _, _) = content { return true }
        return false
    }

    var affectedArea: CGRect {
        switch content {
        case .text(_, let rect): return rect.intersection(clip)
        case let .stroke(tool, points, style, scale):
            let padding: CGFloat = switch tool {
            case .arrow: style.lineWidth * scale * 2
            case .mosaic: style.mosaic == .brush ? style.diameter * scale / 2 : 0
            default: style.lineWidth * scale / 2
            }
            var bounds = CGRect.null
            for point in points { bounds = bounds.union(CGRect(origin: point, size: .zero)) }
            return bounds.insetBy(dx: -padding - 1, dy: -padding - 1).integral.intersection(clip)
        }
    }
}

struct StrokeDraft {
    let tool: AnnotationTool
    let style: ToolStyle
    let clip: CGRect
    let scale: CGFloat
    var points: [CGPoint]

    var continuous: Bool { tool == .pen || (tool == .mosaic && style.mosaic == .brush) }

    mutating func update(_ point: CGPoint) {
        let next = clip.clamping(point)
        guard points.last != next else { return }
        if continuous || points.count == 1 { points.append(next) }
        else { points[1] = next }
    }

    var annotation: Annotation? {
        guard let start = points.first, let end = points.last else { return nil }
        if !continuous {
            guard start != end, tool == .arrow || (start.x != end.x && start.y != end.y) else { return nil }
        }
        return Annotation(clip: clip, content: .stroke(tool, points, style, scale: scale))
    }
}

extension Annotation {
    /// Filled geometry used by both the renderer and the blank-area double-click check.
    var inkPath: CGPath? {
        guard case let .stroke(tool, points, style, scale) = content,
              let start = points.first, let end = points.last else { return nil }
        let box = CGRect.spanning(start, end)
        let width = style.lineWidth * scale
        switch tool {
        case .rectangle, .ellipse:
            let path = tool == .rectangle ? CGPath(rect: box, transform: nil) : CGPath(ellipseIn: box, transform: nil)
            return style.filled ? path : path.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        case .arrow:
            let length = hypot(end.x - start.x, end.y - start.y)
            guard length > 0 else { return nil }
            let head = min(width * 3, length / 2)
            let shaft = min(width / 2, head / 3)
            let transform = CGAffineTransform(translationX: end.x, y: end.y)
                .rotated(by: atan2(end.y - start.y, end.x - start.x))
            let path = CGMutablePath()
            path.addLines(between: [
                .zero, CGPoint(x: -head, y: -head / 2), CGPoint(x: -head, y: -shaft),
                CGPoint(x: -length, y: -shaft), CGPoint(x: -length, y: shaft),
                CGPoint(x: -head, y: shaft), CGPoint(x: -head, y: head / 2)
            ], transform: transform)
            path.closeSubpath()
            return path
        case .pen, .mosaic:
            if tool == .mosaic, style.mosaic != .brush { return CGPath(rect: box.integral, transform: nil) }
            let diameter = tool == .pen ? width : style.diameter * scale
            if points.count == 1 {
                let dot = CGRect(origin: start, size: .zero).insetBy(dx: -diameter / 2, dy: -diameter / 2)
                return CGPath(ellipseIn: dot, transform: nil)
            }
            let path = CGMutablePath()
            path.addLines(between: points)
            return path.copy(strokingWithWidth: diameter, lineCap: .round, lineJoin: .round, miterLimit: 10)
        case .text: return nil
        }
    }

    func covers(_ point: CGPoint) -> Bool {
        guard affectedArea.contains(point) else { return false }
        if case .text = content { return true }
        return inkPath?.contains(point) == true
    }
}
