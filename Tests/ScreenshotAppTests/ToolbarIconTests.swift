import AppKit
import Testing
@testable import ScreenshotApp

@MainActor
struct ToolbarIconTests {
    @Test func mosaicAndTextAtButtonSize() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try fixture.drag(fixture.start, fixture.end)
        let bar = fixture.window.canvas.toolbar.bar
        for state in [nil, AnnotationTool.mosaic, .text] {
            if let state { try fixture.click(.choose(state)) }
            #expect(fixture.controller.editor.tool == state)
            for scale in [1, 2] {
                let bitmap = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(bar.bounds.width) * scale,
                    pixelsHigh: Int(bar.bounds.height) * scale, bitsPerSample: 8,
                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0
                ))
                bitmap.size = bar.bounds.size
                bar.cacheDisplay(in: bar.bounds, to: bitmap)
                for tool in [AnnotationTool.mosaic, .text] {
                    let buttons = bar.subviews.compactMap { $0 as? NSButton }
                    let button = try #require(buttons.first { $0.toolTip == tool.rawValue })
                    #expect(button.frame.size == CGSize(width: 31, height: 30))
                    #expect(button.image?.size == CGSize(width: 18, height: 18))
                    #expect(button.imagePosition == .imageOnly)
                    #expect((button.layer?.backgroundColor != nil) == (state == tool))
                    _ = try fixture.button(.choose(tool))

                    func color(_ x: Int, _ y: Int) throws -> NSColor {
                        let column = Int((button.frame.midX + CGFloat(x)) * CGFloat(scale))
                        let row = Int((button.frame.midY + CGFloat(y)) * CGFloat(scale))
                        return try #require(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB))
                    }
                    if tool == .mosaic {
                        for row in 0 ..< 4 {
                            for column in 0 ..< 4 {
                                let cell = try color(4 * column - 6, 4 * row - 6)
                                if (column + row).isMultiple(of: 2) {
                                    #expect(max(cell.redComponent, cell.greenComponent, cell.blueComponent) < 0.1)
                                } else {
                                    #expect(min(cell.redComponent, cell.greenComponent, cell.blueComponent) > 0.9)
                                }
                            }
                        }
                    } else {
                        // Crossbar, stem and frame, with whitespace beside the stem.
                        for (x, y) in [(-3, -4), (3, -4), (0, 3), (-8, 0)] {
                            let ink = try color(x, y)
                            #expect(ink.redComponent < 0.35)
                            if state == .text { #expect(ink.greenComponent > ink.redComponent + 0.25) }
                        }
                        #expect(try color(-3, 3).redComponent > 0.7)
                    }
                }
                if let directory = ProcessInfo.processInfo.environment["SCREENSHOT_TEST_ARTIFACTS"] {
                    let root = URL(filePath: directory, directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    let name = state == .mosaic ? "mosaic" : state == .text ? "text" : "normal"
                    let file = root.appendingPathComponent("toolbar-\(name)-\(scale)x.png")
                    try bitmap.representation(using: .png, properties: [:])?.write(to: file)
                }
            }
        }
    }
}
