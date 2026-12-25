import CoreGraphics
import Foundation

enum ViewfinderError: Error {
    case invalidImage
    case displayMismatch
    case alreadyVisible
}

struct ViewfinderSample: Equatable {
    let x: Int
    let y: Int
    let hex: String

    static let radius = 7
    static let diameter = 2 * radius + 1

    var region: CGRect {
        CGRect(x: x - Self.radius, y: y - Self.radius, width: Self.diameter, height: Self.diameter)
    }
}

/// Immutable top-left-origin screen pixels shared by the canvas and magnifier.
struct ViewfinderFrame: Sendable {
    let image: CGImage
    private let pixels: Data

    init(_ source: CGImage) throws {
        let end = CaptureTiming.begin("Normalize pixels")
        defer { end() }
        guard source.width > 0, source.height > 0, !source.isMask,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
        else { throw ViewfinderError.invalidImage }

        // ScreenCaptureKit normally supplies BGRA. Other profiles and formats
        // must be converted by ColorSync before interpreting the channel bytes.
        let bitmap: CGImage
        if source.colorSpace == sRGB, source.bitsPerComponent == 8, source.bitsPerPixel == 32,
           source.bitmapInfo.contains(.byteOrder32Little), source.decode == nil,
           source.alphaInfo == .premultipliedFirst || source.alphaInfo == .noneSkipFirst {
            bitmap = source
        } else {
            let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let context = CGContext(
                data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: sRGB, bitmapInfo: layout
            ) else { throw ViewfinderError.invalidImage }
            context.setBlendMode(.copy)
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
            guard let converted = context.makeImage() else { throw ViewfinderError.invalidImage }
            bitmap = converted
        }

        // Keep a single backing store even when the source provider had to copy its data.
        guard let bytes = bitmap.dataProvider?.data,
              bitmap.bytesPerRow >= bitmap.width * 4,
              CFDataGetLength(bytes) / bitmap.bytesPerRow >= bitmap.height,
              let provider = CGDataProvider(data: bytes),
              let image = CGImage(
                width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bitmap.bytesPerRow, space: sRGB, bitmapInfo: bitmap.bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              )
        else { throw ViewfinderError.invalidImage }
        self.image = image
        pixels = bytes as Data
    }

    func withPixelBytes(_ body: (UnsafeRawPointer) throws -> Void) rethrows {
        try pixels.withUnsafeBytes { try body($0.baseAddress!) }
    }

    func sample(at point: CGPoint, in canvas: CGSize) -> ViewfinderSample {
        func coordinate(_ value: CGFloat, length: CGFloat, pixels: Int) -> Int {
            guard length > 0, value.isFinite else { return 0 }
            let scaled = min(max(value, 0), length) * CGFloat(pixels) / length
            return min(Int(scaled), pixels - 1)
        }
        let x = coordinate(point.x, length: canvas.width, pixels: image.width)
        let y = coordinate(point.y, length: canvas.height, pixels: image.height)
        let offset = y * image.bytesPerRow + x * 4
        let pixel = pixels[offset ..< offset + 4]
        let alpha = image.alphaInfo == .noneSkipFirst ? 255 : Int(pixel[offset + 3])
        func channel(_ index: Int) -> Int {
            guard alpha > 0 else { return 0 }
            return min(255, (Int(pixel[offset + index]) * 255 + alpha / 2) / alpha)
        }
        let hex = String(format: "#%02X%02X%02X", channel(2), channel(1), channel(0))
        return ViewfinderSample(x: x, y: y, hex: hex)
    }
}
