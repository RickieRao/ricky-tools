import AppKit
import Testing
@testable import ScreenshotApp

private func viewfinderTestImage(
    _ bytes: [UInt8], width: Int, rowBytes: Int,
    profile: CFString = CGColorSpace.sRGB,
    layout: CGBitmapInfo = .byteOrder32Little,
    alpha: CGImageAlphaInfo = .premultipliedFirst
) throws -> CGImage {
    let space = try #require(CGColorSpace(name: profile))
    let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    return try #require(CGImage(
        width: width, height: bytes.count / rowBytes, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: rowBytes, space: space, bitmapInfo: layout.union(.init(rawValue: alpha.rawValue)),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ))
}

struct ViewfinderFrameTests {
    @Test func opaqueCropKeepsPremultipliedColorAndSkipsPadding() async throws {
        for alpha in [CGImageAlphaInfo.premultipliedFirst, .noneSkipFirst] {
            let source = try viewfinderTestImage([
                0, 0, 0, 255, 12, 34, 56, 128, 1, 2, 3, 4,
                0, 0, 0, 255, 78, 90, 12, 100, 5, 6, 7, 8
            ], width: 2, rowBytes: 12, alpha: alpha)
            let renderer = try FrameRenderer(frozen: ViewfinderFrame(source))
            let flat = try await renderer.flatten(history: [], crop: CGRect(x: 1, y: 0, width: 1, height: 2))
            let bytes = try #require(flat.image.dataProvider?.data) as Data
            #expect(Array(bytes) == [12, 34, 56, 255, 78, 90, 12, 255])
        }
    }

    @Test func paddedRowsAndFlippedCanvas() throws {
        let source = try viewfinderTestImage([
            255, 122, 0, 255, 0, 0, 255, 255, 1, 2, 3, 4,
            0, 255, 0, 255, 0, 0, 0, 255, 5, 6, 7, 8,
        ], width: 2, rowBytes: 12)
        let frame = try ViewfinderFrame(source)
        let size = CGSize(width: 1, height: 1)
        #expect(frame.sample(at: .zero, in: size) == ViewfinderSample(x: 0, y: 0, hex: "#007AFF"))
        #expect(frame.sample(at: CGPoint(x: 0.5, y: 0.49), in: size).hex == "#FF0000")
        #expect(frame.sample(at: CGPoint(x: -1, y: 0.5), in: size).hex == "#00FF00")
        #expect(frame.sample(at: CGPoint(x: 1, y: 1), in: size) == ViewfinderSample(x: 1, y: 1, hex: "#000000"))
        #expect(frame.sample(at: .zero, in: size).region == CGRect(x: -7, y: -7, width: 15, height: 15))
    }

    @Test func samplesActualPixelDimensionsWithoutRoundingUp() throws {
        let source = try viewfinderTestImage(
            Array(repeating: 255, count: 300 * 180 * 4), width: 300, rowBytes: 1200
        )
        let frame = try ViewfinderFrame(source)
        let size = CGSize(width: 144, height: 90)
        let sample = frame.sample(at: CGPoint(x: 100, y: 67.5), in: size)
        #expect(sample == ViewfinderSample(x: 208, y: 135, hex: "#FFFFFF"))
        #expect(sample.region == CGRect(x: 201, y: 128, width: 15, height: 15))
    }

    @Test func convertsWideColorRatherThanRelabelingChannels() throws {
        let source = try viewfinderTestImage(
            [204, 102, 51, 255], width: 1, rowBytes: 4,
            profile: CGColorSpace.displayP3, layout: .byteOrder32Big, alpha: .premultipliedLast
        )
        let frame = try ViewfinderFrame(source)
        let displayP3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let standardRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let color = try #require(CGColor(colorSpace: displayP3, components: [0.8, 0.4, 0.2, 1]))
        let reference = try #require(color.converted(to: standardRGB, intent: .defaultIntent, options: nil))
        let components = try #require(reference.components)
        let pixel = try #require(frame.image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(pixel))
        for index in 0...2 {
            #expect(abs(Int(bytes[2 - index]) - Int((components[index] * 255).rounded())) <= 1)
        }
        #expect(frame.sample(at: .zero, in: CGSize(width: 1, height: 1)).hex != "#CC6633")
    }

    @Test func convertedRowsStayTopDownAndAlphaIsUnassociated() throws {
        let source = try viewfinderTestImage(
            [128, 0, 0, 128, 0, 0, 255, 255],
            width: 1, rowBytes: 4, layout: .byteOrder32Big, alpha: .premultipliedLast
        )
        let frame = try ViewfinderFrame(source)
        let size = CGSize(width: 1, height: 2)
        #expect(frame.sample(at: .zero, in: size).hex == "#FF0000")
        #expect(frame.sample(at: CGPoint(x: 0, y: 1), in: size).hex == "#0000FF")
    }
}

@MainActor
struct ViewfinderInteractionTests {
    @Test func cardAvoidsSampleAndStaysInsideSafeArea() {
        for area in [CGRect(x: 0, y: 36, width: 1440, height: 864), CGRect(x: 0, y: 0, width: 320, height: 240)] {
            for x in [area.minX, area.midX, area.maxX] {
                for y in [CGFloat.zero, area.minY, area.midY, area.maxY] {
                    let point = CGPoint(x: x, y: y)
                    let card = ViewfinderCanvas.cardFrame(at: point, within: area)
                    #expect(area.contains(card))
                    #expect(!card.contains(point))
                    #expect(!card.isEmpty)
                }
            }
        }
    }

    @Test func onlyVisibleSampleCanBeCopied() throws {
        let image = try viewfinderTestImage([255, 122, 0, 255], width: 1, rowBytes: 4)
        let canvas = ViewfinderCanvas(frame: CGRect(x: 0, y: 0, width: 640, height: 480), frozen: try ViewfinderFrame(image))
        #expect(canvas.displayedColor == nil)
        canvas.showSample(at: .zero, safeArea: canvas.bounds)
        #expect(canvas.displayedColor == "#007AFF")
        canvas.showCopyFailure()
        #expect(canvas.displayedColor == "#007AFF")
        canvas.hideSample()
        #expect(canvas.displayedColor == nil)
    }

    @Test func handlesSingleKeyPressOnlyAndNeverCopiesDuringDrag() throws {
        func command(_ characters: String, flags: NSEvent.ModifierFlags = [], held: Bool = false, buttons: Int = 0) throws -> ViewfinderCommand? {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: held, keyCode: 0
            ))
            return ViewfinderCommand(event: event, mouseButtons: buttons)
        }
        #expect(try command("\u{1b}") == .cancel)
        #expect(try command("c", flags: .command) == .copyColor)
        #expect(try command("C", flags: [.capsLock, .command]) == .copyColor)
        #expect(try command("c", flags: .command, buttons: 1) == nil)
        #expect(try command("c", flags: [.shift, .command]) == nil)
        #expect(try command("c", flags: .command, held: true) == nil)
        #expect(try command("\u{1b}", held: true) == nil)
        #expect(try command("\r") == nil)
    }

    @Test func missingDisplayNeverPresentsPartialOverlay() {
        let controller = ViewfinderController()
        #expect(throws: ViewfinderError.displayMismatch) {
            try controller.present(frames: [:]) { _ in Issue.record("Unexpected completion") }
        }
        controller.dismiss()
    }
}
