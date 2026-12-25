import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ScreenshotApp

enum SyntheticFrame {
    static func make(width: Int = 96, height: Int = 80, secret: UInt32 = 0xFFFFFFFF,
                     padding: Int = 0) throws -> ViewfinderFrame {
        let stride = width + padding
        var pixels = Array(repeating: UInt32(0xFF102030), count: stride * height)
        for y in 0 ..< height {
            pixels[y * stride] = 0xFFFF0000
            pixels[(y + 1) * stride - 1] = 0xFF0000FF
            if (17 ..< 29).contains(y), width >= 42 {
                for x in 15 ..< 42 { pixels[y * stride + x] = secret }
            }
        }
        pixels[0] = 0xFF34C759
        pixels[(height - 1) * stride] = 0xFF007AFF
        let data = pixels.withUnsafeBytes { Data($0) }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride * 4,
            space: space, bitmapInfo: .byteOrder32Little.union(.init(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        return try ViewfinderFrame(image)
    }

    static func decode(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        // Exclude EXIF, free text, additional images and trailing bytes. Inspect the actual PNG chunks.
        var offset = 8
        var chunks = [String]()
        while offset + 12 <= data.count {
            let size = data[offset ..< offset + 4].reduce(0) { $0 * 256 + Int($1) }
            let name = String(decoding: data[offset + 4 ..< offset + 8], as: UTF8.self)
            chunks.append(name)
            offset += size + 12
        }
        #expect(offset == data.count)
        #expect(chunks.last == "IEND")
        #expect(Set(chunks).isSubset(of: ["IHDR", "IDAT", "IEND", "sRGB", "iCCP", "gAMA", "cHRM", "pHYs", "cICP"]))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    static func sample(_ image: CGImage, _ x: Int, _ y: Int) throws -> String {
        try ViewfinderFrame(image).sample(at: CGPoint(x: x, y: y), in: CGSize(width: image.width, height: image.height)).hex
    }
}

struct FrameRendererTests {
    let clip = CGRect(x: 5, y: 7, width: 80, height: 60)
    let screen = CGRect(x: 0, y: 0, width: 96, height: 80)
    let first = CGPoint(x: 15.9, y: 17.9)
    let last = CGPoint(x: 41.1, y: 28.1)

    func stroke(_ tool: AnnotationTool, _ points: [CGPoint], _ style: ToolStyle = ToolStyle()) -> Annotation {
        Annotation(clip: clip, content: .stroke(tool, points, style, scale: 1))
    }

    @Test func tightCropAndRows() async throws {
        let renderer = FrameRenderer(frozen: try SyntheticFrame.make(padding: 12))
        let cropped = try await renderer.flatten(history: [], crop: CGRect(x: 0, y: 0, width: 5, height: 80))
        #expect(cropped.image.bytesPerRow == 20)
        #expect(cropped.image.dataProvider?.data.map(CFDataGetLength) == 1600)
        let png = try SyntheticFrame.decode(PNGEncoder.encode(cropped))
        #expect(png.width == 5 && png.height == 80)
        #expect(try SyntheticFrame.sample(png, 0, 0) == "#34C759")
        #expect(try SyntheticFrame.sample(png, 0, 79) == "#007AFF")
        #expect(try SyntheticFrame.sample(png, 4, 79) == "#102030")
    }

    @Test func hiddenSourceCannotAffectMosaicOrPNG() async throws {
        let blackout = stroke(.mosaic, [last, first], ToolStyle(mosaic: .blackout))
        let brush = stroke(.mosaic, [CGPoint(x: 14, y: 20), CGPoint(x: 41, y: 25)])
        let box = stroke(.mosaic, [first, last], ToolStyle(mosaic: .box))
        var results: [Data] = []
        for secret: UInt32 in [0xFFFFFFFF, 0xFFFF0000] {
            let renderer = FrameRenderer(frozen: try SyntheticFrame.make(secret: secret))
            let black = try await renderer.flatten(history: [blackout], crop: screen).image
            let pixels = try #require(black.dataProvider?.data) as Data
            for y in 17 ..< 29 {
                for x in 15 ..< 42 {
                    let start = (y * 96 + x) * 4
                    #expect(Array(pixels[start ..< start + 4]) == [0, 0, 0, 255])
                }
            }
            #expect(try SyntheticFrame.sample(black, 14, 17) == "#102030")
            let history = [blackout, brush, box]
            _ = try await renderer.flatten(history: history, crop: CGRect(x: 55, y: 40, width: 6, height: 4))
            let expanded = try await renderer.flatten(history: history, crop: clip)
            let png = try PNGEncoder.encode(expanded)
            let decoded = try ViewfinderFrame(SyntheticFrame.decode(png))
            results.append(try #require(decoded.image.dataProvider?.data) as Data)
            let undone = try await renderer.flatten(history: [blackout], crop: screen)
            #expect(try #require(undone.image.dataProvider?.data) as Data == pixels)
            let original = try await renderer.flatten(history: [], crop: screen)
            #expect(try SyntheticFrame.sample(original.image, 20, 20) != "#000000")
        }
        #expect(results[0] == results[1])
    }

    @Test func shapesDotsClipsAndPreviewMatch() async throws {
        let renderer = FrameRenderer(frozen: try SyntheticFrame.make())
        let history = [
            stroke(.rectangle, [first, last]),
            stroke(.ellipse, [first, last], ToolStyle(ink: .yellow, filled: true)),
            stroke(.arrow, [CGPoint(x: 70, y: 35), CGPoint(x: 30, y: 35)], ToolStyle(ink: .blue)),
            stroke(.pen, [CGPoint(x: 5, y: 40)], ToolStyle(ink: .green, lineWidth: 6)),
            stroke(.pen, [CGPoint(x: 10, y: 50), CGPoint(x: 60, y: 50), CGPoint(x: 72, y: 62)]),
            stroke(.mosaic, [CGPoint(x: 28, y: 25)]),
            stroke(.mosaic, [first, last], ToolStyle(mosaic: .box))
        ]
        for index in history.indices {
            let previous = Array(history.prefix(index))
            let preview = try await renderer.preview(history: previous, draft: history[index])
            let draft = try #require(preview.draft)
            let committed = try await renderer.flatten(history: previous + [history[index]], crop: draft.rect)
            let rendered = try #require(draft.image.dataProvider?.data) as Data
            #expect(try #require(committed.image.dataProvider?.data) as Data == rendered)
        }
        let image = try await renderer.flatten(history: Array(history.prefix(5)), crop: screen).image
        #expect(try SyntheticFrame.sample(image, 16, 18) == "#FF3B30")
        #expect(try SyntheticFrame.sample(image, 30, 24) == "#FFCC00")
        #expect(try SyntheticFrame.sample(image, 35, 35) == "#007AFF")
        #expect(try SyntheticFrame.sample(image, 29, 35) == "#102030")
        #expect(try SyntheticFrame.sample(image, 5, 40) == "#34C759")
        #expect(try SyntheticFrame.sample(image, 4, 40) == "#102030")
        #expect(try SyntheticFrame.sample(image, 25, 50) == "#FF3B30")
    }
}
