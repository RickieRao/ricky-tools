import Accelerate
import CoreGraphics
import Foundation

enum RenderFailure: Error { case invalidRegion, allocation, encoding }

struct FlattenedImage: Sendable {
    let image: CGImage
    fileprivate init(_ image: CGImage) { self.image = image }
}

struct RenderPatch: Sendable {
    let rect: CGRect
    let image: CGImage
}

struct RenderPreview: Sendable {
    let tiles: [Int: RenderPatch]
    let draft: RenderPatch?
}

extension Annotation {
    /// The canvas and flattened output both pass a top-left, pixel-space context.
    func drawInk(in context: CGContext) {
        guard case let .stroke(tool, _, style, _) = content, tool != .mosaic, let path = inkPath else { return }
        context.saveGState()
        context.clip(to: clip)
        context.addPath(path)
        context.setFillColor(style.ink.color)
        context.fillPath()
        context.restoreGState()
    }
}

/// All mutable pixels belong to one display and stay inside this actor.
/// The UI receives independent tiles, never a copy-on-write snapshot of the working surface.
actor FrameRenderer {
    private let frozen: ViewfinderFrame
    private var surface: Bitmap?
    private var applied: [UUID] = []
    private var tiles: [Int: RenderPatch] = [:]

    init(frozen: ViewfinderFrame) { self.frozen = frozen }

    func preview(history: [Annotation], draft: Annotation?) throws -> RenderPreview {
        let end = CaptureTiming.begin("Render preview")
        defer { end() }
        try synchronize(history)
        guard let draft else { return RenderPreview(tiles: tiles, draft: nil) }
        var area = draft.affectedArea
        if case .stroke(.mosaic, _, let style, let scale) = draft.content, style.mosaic != .blackout {
            let grid = CGFloat(Bitmap.gridSize(scale))
            area = area.insetBy(dx: -grid, dy: -grid).intersection(draft.clip)
        }
        let scratch = try Bitmap(rect: area)
        try copyPixels(into: scratch)
        scratch.draw(draft)
        let patch = try RenderPatch(rect: area, image: scratch.snapshot())
        return RenderPreview(tiles: tiles, draft: patch)
    }

    func flatten(history: [Annotation], crop: CGRect) throws -> FlattenedImage {
        let end = CaptureTiming.begin("Flatten crop")
        defer { end() }
        try synchronize(history)
        let output = try Bitmap(rect: crop)
        try copyPixels(into: output)
        return try FlattenedImage(output.snapshot())
    }

    private func copyPixels(into bitmap: Bitmap) throws {
        if let surface {
            try bitmap.copy(from: surface.bytes, stride: surface.context.bytesPerRow, bounds: surface.rect)
        } else {
            try bitmap.load(frozen)
        }
    }

    private func synchronize(_ history: [Annotation]) throws {
        try Task.checkCancellation()
        let ids = history.map(\.id)
        if applied == ids { return }
        let end = CaptureTiming.begin(ids.starts(with: applied) ? "Apply annotation" : "Replay history")
        defer { end() }
        if !ids.starts(with: applied) {
            applied.removeAll()
            tiles.removeAll()
            surface = nil
        }
        guard !history.isEmpty else { return }
        if surface == nil {
            let rect = CGRect(x: 0, y: 0, width: frozen.image.width, height: frozen.image.height)
            let bitmap = try Bitmap(rect: rect)
            try bitmap.load(frozen)
            surface = bitmap
        }
        guard let surface else { throw RenderFailure.allocation }
        do {
            var changed = Set<Int>()
            let side = 256
            let columns = (frozen.image.width + side - 1) / side
            for annotation in history.dropFirst(applied.count) {
                try Task.checkCancellation()
                let area = annotation.affectedArea
                guard !area.isEmpty, surface.rect.contains(annotation.clip) else { throw RenderFailure.invalidRegion }
                surface.draw(annotation)
                for row in Int(area.minY) / side ... (Int(area.maxY) - 1) / side {
                    for column in Int(area.minX) / side ... (Int(area.maxX) - 1) / side {
                        changed.insert(row * columns + column)
                    }
                }
            }
            for key in changed {
                let tile = CGRect(x: key % columns * side, y: key / columns * side, width: side, height: side)
                let bitmap = try Bitmap(rect: tile.intersection(surface.rect))
                try copyPixels(into: bitmap)
                tiles[key] = try RenderPatch(rect: bitmap.rect, image: bitmap.snapshot())
            }
            applied = ids
        } catch {
            // A failed partial replay cannot be used as the source of another edit.
            applied.removeAll()
            tiles.removeAll()
            self.surface = nil
            throw error
        }
    }
}

private final class Bitmap {
    let rect: CGRect
    let context: CGContext
    let bytes: UnsafeMutableRawPointer

    init(rect: CGRect) throws {
        guard !rect.isEmpty, rect == rect.integral, rect.minX >= 0, rect.minY >= 0,
              let width = Int(exactly: rect.width), let height = Int(exactly: rect.height)
        else { throw RenderFailure.invalidRegion }
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: format),
              let data = context.data else { throw RenderFailure.allocation }
        self.rect = rect
        self.context = context
        bytes = data
        context.translateBy(x: -rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
    }

    func load(_ source: ViewfinderFrame) throws {
        let image = source.image
        guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(rect)
        else { throw RenderFailure.invalidRegion }
        try source.withPixelBytes { pointer in
            let offset = Int(rect.minY) * image.bytesPerRow + Int(rect.minX) * 4
            let height = vImagePixelCount(context.height), width = vImagePixelCount(context.width)
            var input = vImage_Buffer(data: .init(mutating: pointer + offset), height: height,
                                      width: width, rowBytes: image.bytesPerRow)
            var output = vImage_Buffer(data: bytes, height: height, width: width, rowBytes: context.bytesPerRow)
            // BGRA stores alpha last. Keep premultiplied RGB on black and discard any unused capture byte.
            let lastChannel: UInt8 = 0b0001
            guard vImageOverwriteChannelsWithScalar_ARGB8888(255, &input, &output, lastChannel, 0) == kvImageNoError
            else { throw RenderFailure.invalidRegion }
        }
    }

    func copy(from source: UnsafeRawPointer, stride: Int, bounds: CGRect) throws {
        guard bounds.contains(rect) else { throw RenderFailure.invalidRegion }
        let start = Int(rect.minY - bounds.minY) * stride + Int(rect.minX - bounds.minX) * 4
        for row in 0 ..< context.height {
            memcpy(bytes + row * context.bytesPerRow, source + start + row * stride, context.width * 4)
        }
    }

    func snapshot() throws -> CGImage {
        guard let image = context.makeImage() else { throw RenderFailure.allocation }
        return image
    }

    func draw(_ annotation: Annotation) {
        context.saveGState()
        defer { context.restoreGState() }
        switch annotation.content {
        case .text(let image, let frame):
            context.clip(to: annotation.clip)
            context.translateBy(x: 0, y: frame.minY + frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: frame)
        case let .stroke(.mosaic, _, style, scale):
            guard let path = annotation.inkPath else { return }
            context.clip(to: annotation.clip)
            context.addPath(path)
            context.setShouldAntialias(false)
            if style.mosaic == .blackout {
                context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
                context.fillPath()
            } else {
                context.clip()
                pixelate(in: annotation.affectedArea, clip: annotation.clip, grid: Self.gridSize(scale))
            }
        case .stroke:
            annotation.drawInk(in: context)
        }
    }

    static func gridSize(_ scale: CGFloat) -> Int { max(1, Int((8 * scale).rounded())) }

    private func pixelate(in area: CGRect, clip: CGRect, grid: Int) {
        // Each cell is disjoint. Read the whole previous cell before overwriting its masked portion.
        let source = bytes.assumingMemoryBound(to: UInt8.self)
        let region = clip.intersection(rect)
        for y in stride(from: Int(area.minY) / grid * grid, to: Int(area.maxY), by: grid) {
            for x in stride(from: Int(area.minX) / grid * grid, to: Int(area.maxX), by: grid) {
                let cell = CGRect(x: x, y: y, width: grid, height: grid).intersection(region)
                var blue = 0, green = 0, red = 0
                let column = Int(cell.minX - rect.minX) * 4
                for row in Int(cell.minY - rect.minY) ..< Int(cell.maxY - rect.minY) {
                    var pixel = source + row * context.bytesPerRow + column
                    for _ in 0 ..< Int(cell.width) {
                        blue += Int(pixel[0])
                        green += Int(pixel[1])
                        red += Int(pixel[2])
                        pixel += 4
                    }
                }
                let count = Int(cell.width * cell.height)
                func mean(_ sum: Int) -> CGFloat { CGFloat((sum + count / 2) / count) / 255 }
                context.setFillColor(red: mean(red), green: mean(green), blue: mean(blue), alpha: 1)
                context.fill(cell)
            }
        }
    }
}
