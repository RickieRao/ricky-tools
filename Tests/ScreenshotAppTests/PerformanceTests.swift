import AppKit
import Testing
@testable import ScreenshotApp

@MainActor
struct PerformanceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SCREENSHOT_BENCHMARK"] == "1"))
    func syntheticEditingAndCopy() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let frame = try SyntheticFrame.make(width: 3840, height: 2160)
        let renderer = FrameRenderer(frozen: frame)
        let clip = CGRect(x: 300, y: 180, width: 1920, height: 1080)
        let history = (0 ..< 10).map { index in
            let start = CGPoint(x: 350 + index * 60, y: 220 + index * 65)
            let end = CGPoint(x: 930 + index * 85, y: 510 + index * 69)
            return Annotation(clip: clip, content: .stroke(index == 9 ? .mosaic : .arrow, [start, end],
                                                         ToolStyle(mosaic: .blackout), scale: 2))
        }
        _ = try await renderer.preview(history: history, draft: nil)
        let clock = ContinuousClock()
        var previews = [Duration](), crops = [Duration](), encodes = [Duration](), copies = [Duration]()
        for index in 0 ..< 50 {
            let draft = Annotation(clip: clip, content: .stroke(
                .mosaic, [CGPoint(x: 440, y: 560), CGPoint(x: 910 + index, y: 705)], ToolStyle(), scale: 2
            ))
            let start = clock.now
            _ = try await renderer.preview(history: history, draft: draft)
            let copying = clock.now
            previews.append(start.duration(to: copying))
            let flat = try await renderer.flatten(history: history, crop: clip)
            let encoding = clock.now
            crops.append(copying.duration(to: encoding))
            let png = try await Self.encode(flat)
            encodes.append(encoding.duration(to: clock.now))
            try #require(ExportSession.copyPNG(to: board, data: png))
            copies.append(copying.duration(to: clock.now))
        }
        for (name, durations) in [("preview", previews), ("crop", crops), ("encode", encodes), ("copy", copies)] {
            let sorted = durations.sorted()
            func milliseconds(_ index: Int) -> String {
                String(format: "%.2f", sorted[index] / Duration.milliseconds(1))
            }
            print("Synthetic \(name) n=50 median=\(milliseconds(24))ms p95=\(milliseconds(47))ms")
        }
    }

    private nonisolated static func encode(_ image: FlattenedImage) async throws -> Data {
        try PNGEncoder.encode(image)
    }
}
