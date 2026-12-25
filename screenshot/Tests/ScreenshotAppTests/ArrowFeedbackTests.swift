import AppKit
import Testing
@testable import ScreenshotApp

@MainActor
struct ArrowFeedbackTests {
    // Render the actual canvas into an sRGB bitmap at the frozen frame's scale.
    // Exclude the toolbar and other subviews. No desktop pixels are sampled.
    private func draw(_ canvas: ViewfinderCanvas, in rect: CGRect) throws -> CGContext {
        let scale = canvas.mapping.scaleX
        let context = try #require(CGContext(
            data: nil, width: Int(rect.width * scale), height: Int(rect.height * scale),
            bitsPerComponent: 8, bytesPerRow: Int(rect.width * scale) * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ))
        context.translateBy(x: -rect.minX * scale, y: rect.maxY * scale)
        context.scaleBy(x: scale, y: -scale)
        paint(canvas, in: rect, context: context)
        return context
    }

    private func paint(_ canvas: ViewfinderCanvas, in rect: CGRect, context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        canvas.draw(rect)
    }

    @Test func everyDragCommitAndUndoIsVisibleWithoutYielding() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        try fixture.click(.choose(.arrow))
        let canvas = fixture.window.canvas
        func check(_ count: Int, shortened: Bool = false) throws {
            let context = try draw(canvas, in: CGRect(x: 120, y: 75, width: 300, height: 220))
            let pixels = context.data!.assumingMemoryBound(to: UInt32.self)
            for index in 0 ..< 8 {
                let offset = (15 + index * 25) * 2 * context.width
                let red: UInt32 = 0xFFFF3B30, background: UInt32 = 0xFF102030
                #expect(pixels[offset] == (index < count ? red : background))
                let long = index < count && !(shortened && index == count - 1)
                #expect(pixels[offset + 500] == (long ? red : background))
            }
        }
        for index in 0 ..< 8 {
            let y = 90 + index * 25
            let end = CGPoint(x: 460, y: y)
            try fixture.pointer(.leftMouseDown, CGPoint(x: 80, y: y))
            try fixture.pointer(.leftMouseDragged, end)
            try check(index + 1)
            try fixture.pointer(.leftMouseDragged, CGPoint(x: 240, y: y))
            try check(index + 1, shortened: true)
            try fixture.pointer(.leftMouseUp, end)
            try check(index + 1)
        }
        for count in (0 ..< 8).reversed() {
            if count.isMultiple(of: 2) { try fixture.click(.undo) } else { try fixture.key("z", .command) }
            try check(count)
        }
        #expect(!canvas.isRendering)
        #expect(fixture.controller.editor.history.isEmpty)
    }

    @Test func arrowPreviewMatchesExportAcrossPendingMosaicAndUndo() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        let canvas = fixture.window.canvas
        let region = CGRect(x: 50, y: 75, width: 450, height: 240)
        let reference = FrameRenderer(frozen: try ViewfinderFrame(#require(fixture.frames[SampleDesktop.primary])))
        func previewBytes() throws -> Data {
            let context = try draw(canvas, in: region)
            return Data(bytes: context.data!, count: context.bytesPerRow * context.height)
        }
        func checkPixels() async throws {
            try await waitUntil { !canvas.isRendering }
            let editor = fixture.controller.editor
            let history = editor.history + [editor.draft].compactMap { $0 }
            let flat = try await reference.flatten(history: history, crop: CGRect(
                origin: canvas.mapping.pixels(region.origin), size: CGSize(width: 900, height: 480)
            ))
            let expected = try #require(flat.image.dataProvider?.data) as Data
            let actual = try previewBytes()
            #expect(actual.elementsEqual(expected))
        }
        try fixture.click(.choose(.arrow))
        try fixture.drag(CGPoint(x: 91, y: 97), CGPoint(x: 423, y: 258))
        let first = try previewBytes()
        try await checkPixels()
        try fixture.click(.choose(.mosaic))
        try fixture.click(.mosaic(.box))
        let start = CGPoint(x: 180, y: 120), end = CGPoint(x: 311, y: 219)
        try fixture.pointer(.leftMouseDown, start)
        try fixture.pointer(.leftMouseDragged, end)
        try await checkPixels()
        let mosaic = try previewBytes()
        #expect(!mosaic.elementsEqual(first))
        try fixture.pointer(.leftMouseUp, end)
        try #require(try previewBytes().elementsEqual(mosaic))
        try fixture.click(.choose(.arrow))
        try fixture.click(.ink(.blue))
        try fixture.drag(CGPoint(x: 476, y: 90), CGPoint(x: 56, y: 271))
        let mixed = try previewBytes()
        try await checkPixels()
        #expect(try previewBytes().elementsEqual(mixed))
        try fixture.click(.undo)
        try await checkPixels()
        try fixture.key("z", .command)
        try await checkPixels()
        try #require(try previewBytes().elementsEqual(first))

        // An obsolete committed preview cannot reappear after immediate undo.
        try fixture.click(.choose(.mosaic))
        try fixture.drag(start, end)
        try fixture.click(.undo)
        try fixture.click(.choose(.arrow))
        try fixture.pointer(.leftMouseDown, start)
        try fixture.pointer(.leftMouseDragged, end)
        try fixture.key("\u{1b}")
        try fixture.pointer(.leftMouseUp, end)
        try await checkPixels()
        try #require(try previewBytes().elementsEqual(first))

        // Cancel a pending raster draft, replace the edit, and export immediately.
        try fixture.click(.choose(.mosaic))
        try fixture.pointer(.leftMouseDown, start)
        try fixture.pointer(.leftMouseDragged, end)
        try fixture.key("\u{1b}")
        try fixture.pointer(.leftMouseUp, end)
        try fixture.click(.choose(.arrow))
        try fixture.drag(CGPoint(x: 85, y: 211), CGPoint(x: 472, y: 211))
        let expected = try previewBytes()
        try fixture.key("c", .command)
        try await waitUntil { !fixture.results.isEmpty }
        let png = try SyntheticFrame.decode(#require(fixture.files.board.data(forType: .png)))
        let crop = try #require(png.cropping(to: CGRect(x: 40, y: 70, width: 900, height: 480)))
        let flat = try await FrameRenderer(frozen: ViewfinderFrame(crop)).flatten(
            history: [], crop: CGRect(x: 0, y: 0, width: 900, height: 480)
        )
        let actual = try #require(flat.image.dataProvider?.data) as Data
        #expect(actual.elementsEqual(expected))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SCREENSHOT_BENCHMARK"] == "1"))
    func rapidArrowsAndUndo() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        fixture.controller.dismiss()
        let bounds = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        fixture.layout[SampleDesktop.primary] = DisplayGeometry(
            frame: bounds, scale: 2, rotation: 0, colorProfile: nil, safeArea: bounds
        )
        fixture.frames[SampleDesktop.primary] = try SyntheticFrame.make(width: 3456, height: 2234).image
        try fixture.present()
        try fixture.drag(.zero, CGPoint(x: bounds.maxX, y: bounds.maxY))
        try fixture.click(.choose(.arrow))
        let canvas = fixture.window.canvas
        try #require(canvas.mapping.scaleX == 2)
        let strip = CGRect(x: 200, y: 100, width: 1, height: 860)
        func visible() throws -> [Int] {
            let context = try draw(canvas, in: strip)
            let pixels = context.data!.assumingMemoryBound(to: UInt32.self)
            return (0 ..< 6).filter { index in
                let row = (50 + index * 60) * 2
                return pixels[row * context.width] == 0xFFFF3B30
            }
        }
        func waitForCount(_ count: Int) async throws {
            let start = ContinuousClock.now
            while try visible() != Array(0 ..< count) {
                try #require(start.duration(to: .now) < .seconds(10))
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        func elapsed(_ start: ContinuousClock.Instant) -> String {
            String(format: "%.2f", start.duration(to: .now) / .milliseconds(1))
        }
        try #require(try visible().isEmpty)
        for index in 0 ..< 6 {
            let y = 100 + index * 60
            try fixture.pointer(.leftMouseDown, CGPoint(x: 100, y: y))
            for step in 1 ... 10 {
                try fixture.pointer(.leftMouseDragged, CGPoint(x: 100 + step * 140, y: y + step * 70))
                try await Task.sleep(for: .milliseconds(8))
            }
            try fixture.pointer(.leftMouseUp, CGPoint(x: 1500, y: y + 700))
            try await Task.sleep(for: .milliseconds(8))
            print("Arrow \(index + 1) visible after 8ms: \(try visible().count)")
        }
        let end = ContinuousClock.now
        try await waitForCount(6)
        print("Arrow burst additional wait \(elapsed(end))ms")
        for count in (0 ..< 6).reversed() {
            let toolbar = count.isMultiple(of: 2)
            let start = ContinuousClock.now
            if toolbar { try fixture.click(.undo) } else { try fixture.key("z", .command) }
            try await waitForCount(count)
            print("Undo \(toolbar ? "toolbar" : "keyboard") remaining=\(count) \(elapsed(start))ms")
        }
        // Repeat with a full, preallocated Retina backing store. Include drawing
        // in every sample and wait for the new shaft to actually reach the probe.
        let context = try draw(canvas, in: bounds)
        let pixels = context.data!.assumingMemoryBound(to: UInt32.self)
        var times = [Duration]()
        for index in 0 ..< 6 {
            let y = 100 + index * 60
            try fixture.pointer(.leftMouseDown, CGPoint(x: 100, y: y))
            for step in 1 ... 10 {
                let end = CGPoint(x: 100 + step * 140, y: y + step * 70)
                let probe = (Int(end.y) - 15) * 2 * context.width + (Int(end.x) - 30) * 2
                let start = ContinuousClock.now
                try fixture.pointer(.leftMouseDragged, end)
                paint(canvas, in: bounds, context: context)
                while pixels[probe] != 0xFFFF3B30 {
                    try #require(start.duration(to: .now) < .seconds(10))
                    try await Task.sleep(for: .milliseconds(1))
                    paint(canvas, in: bounds, context: context)
                }
                times.append(start.duration(to: .now))
            }
            try fixture.pointer(.leftMouseUp, CGPoint(x: 1500, y: y + 700))
            try await Task.sleep(for: .milliseconds(8))
        }
        times.sort()
        print("Full redraw n=60 median=\(times[29]) p95=\(times[56]) max=\(times[59])")
        for count in (0 ..< 6).reversed() {
            let start = ContinuousClock.now
            if count.isMultiple(of: 2) { try fixture.click(.undo) } else { try fixture.key("z", .command) }
            try await waitForCount(count)
            paint(canvas, in: bounds, context: context)
            print("Full redraw undo remaining=\(count) \(elapsed(start))ms")
        }
    }
}
