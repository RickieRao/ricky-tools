import CoreGraphics
import Foundation

extension CGRect {
    func clamping(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(maxX, max(minX, point.x)), y: min(maxY, max(minY, point.y)))
    }

    static func spanning(_ start: CGPoint, _ end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(start.x - end.x), height: abs(start.y - end.y))
    }
}

/// Canvas points and screen pixels both start at the upper left.
struct PixelMapping {
    let bounds: CGRect
    let scaleX: CGFloat
    let scaleY: CGFloat

    init(canvas: CGSize, width: Int, height: Int) {
        bounds = CGRect(x: 0, y: 0, width: width, height: height)
        scaleX = bounds.width / canvas.width
        scaleY = bounds.height / canvas.height
    }

    func pixels(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * scaleX, y: point.y * scaleY)
    }

    func canvas(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX / scaleX, y: rect.minY / scaleY, width: rect.width / scaleX, height: rect.height / scaleY)
    }

    func selection(from start: CGPoint, to end: CGPoint) -> CGRect? {
        let raw = CGRect.spanning(bounds.clamping(start), bounds.clamping(end))
        return raw.isEmpty ? nil : raw.integral
    }
}

struct Selection: Equatable {
    let displayID: CGDirectDisplayID
    let rect: CGRect
    var label: String { "\(Int(rect.width)) × \(Int(rect.height)) px" }
}

enum ResizeHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    private var changesLeft: Bool { [.topLeft, .left, .bottomLeft].contains(self) }
    private var changesRight: Bool { [.topRight, .right, .bottomRight].contains(self) }
    private var changesTop: Bool { [.topLeft, .top, .topRight].contains(self) }
    private var changesBottom: Bool { [.bottomLeft, .bottom, .bottomRight].contains(self) }

    func center(in rect: CGRect, canvas: CGRect = .infinite) -> CGPoint {
        func coordinate(_ low: CGFloat, _ high: CGFloat, lower: CGFloat, upper: CGFloat,
                        isStart: Bool, isEnd: Bool) -> CGFloat {
            // Shift the group as a whole on short axes so even a one-pixel corner crop
            // has three distinct, reachable positions per axis.
            if high - low < 28 {
                let middle = min(upper - 21, max(lower + 21, (low + high) / 2))
                return middle + (isStart ? -14 : isEnd ? 14 : 0)
            }
            return isStart ? low : isEnd ? high : (low + high) / 2
        }
        return CGPoint(
            x: coordinate(rect.minX, rect.maxX, lower: canvas.minX, upper: canvas.maxX,
                          isStart: changesLeft, isEnd: changesRight),
            y: coordinate(rect.minY, rect.maxY, lower: canvas.minY, upper: canvas.maxY,
                          isStart: changesTop, isEnd: changesBottom)
        )
    }

    static func hit(at point: CGPoint, in rect: CGRect, canvas: CGRect = .infinite) -> Self? {
        if rect.contains(point), rect.width < 12 || rect.height < 12 { return nil }
        func distance(_ handle: Self) -> CGFloat {
            let center = handle.center(in: rect, canvas: canvas)
            return hypot(point.x - center.x, point.y - center.y)
        }
        return allCases.filter { distance($0) <= 9 }.min { distance($0) < distance($1) }
    }

    func resize(_ rect: CGRect, by offset: CGPoint, within screen: CGRect) -> CGRect {
        let left = changesLeft ? max(screen.minX, min(rect.maxX - 1, rect.minX + offset.x)) : rect.minX
        let right = changesRight ? min(screen.maxX, max(rect.minX + 1, rect.maxX + offset.x)) : rect.maxX
        let top = changesTop ? max(screen.minY, min(rect.maxY - 1, rect.minY + offset.y)) : rect.minY
        let bottom = changesBottom ? min(screen.maxY, max(rect.minY + 1, rect.maxY + offset.y)) : rect.maxY
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
