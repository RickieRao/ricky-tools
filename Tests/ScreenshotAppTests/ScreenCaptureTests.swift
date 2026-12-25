import AppKit
import ScreenCaptureKit
import Testing
@testable import ScreenshotApp

enum SampleDesktop {
    static let primary: CGDirectDisplayID = 41
    static let secondary: CGDirectDisplayID = 73
    static let landscape = DisplayGeometry(
        frame: CGRect(x: 0, y: 0, width: 60, height: 40),
        scale: 2, rotation: 0, colorProfile: Data([1]), safeArea: .zero
    )
    static let portrait = DisplayGeometry(
        frame: CGRect(x: -40, y: 0, width: 40, height: 60),
        scale: 1, rotation: 90, colorProfile: Data([2]), safeArea: .zero
    )
    static let layout: DisplayLayout = [primary: landscape, secondary: portrait]

    static func size(_ display: DisplayGeometry) throws -> CaptureSize {
        try CaptureSize(display: display, contentRect: display.frame, pointPixelScale: display.scale)
    }

    static func blackImage(width: Int = 120, height: Int = 80) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }
}

@MainActor
struct ScreenCaptureTests {
    // 只模拟 AppKit 报告的窗口属性，不在测试桌面上显示窗口或注册状态项。
    private final class ReportedWindow: NSWindow {
        var reportedNumber: Int?
        var reportedVisible = false
        override var windowNumber: Int { reportedNumber ?? super.windowNumber }
        override var isVisible: Bool { reportedVisible }

        init(number: Int, level: NSWindow.Level, visible: Bool = true) {
            super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            self.level = level
            reportedNumber = number
            reportedVisible = visible
        }
    }

    @Test func menuBarReplicasDoNotBlockCaptureWhenApplicationIsAbsent() throws {
        _ = NSApplication.shared
        let firstVirtualNumber = Int(CGWindowID.max) + 1
        let statusWindows = (1 ... 9).map { ReportedWindow(number: $0 * firstVirtualNumber, level: .statusBar) }
        let hiddenPrompt = ReportedWindow(number: 42, level: .normal, visible: false)
        let windows = statusWindows + [hiddenPrompt]
        #expect(try ScreenCaptureBatch.fallbackWindowIDs(windows, statusWindow: statusWindows.first) == [42])
        #expect(try ScreenCaptureBatch.fallbackWindowIDs(windows, statusWindow: nil) == [42])
    }

    @Test func fallbackStillRejectsUnexpectedVisibleWindows() throws {
        _ = NSApplication.shared
        let button = ReportedWindow(number: 17, level: .statusBar)
        #expect(try ScreenCaptureBatch.fallbackWindowIDs([button], statusWindow: button) == [17])
        for other in [
            ReportedWindow(number: 18, level: .normal),
            ReportedWindow(number: 19, level: .statusBar),
            ReportedWindow(number: Int(CGWindowID.max) + 1, level: .popUpMenu),
        ] {
            #expect(throws: CaptureFailure.unusableFrame) {
                try ScreenCaptureBatch.fallbackWindowIDs([button, other], statusWindow: button)
            }
        }
    }

    @Test func validatesFilterScaleRoundingAndReturnedPixels() throws {
        let screen = SampleDesktop.landscape
        let size = try CaptureSize(
            display: screen, contentRect: CGRect(x: 0, y: 0, width: 59.9, height: 40.1), pointPixelScale: 2
        )
        #expect(size.width == 120)
        #expect(size.height == 80)
        #expect(try size.accepts(SampleDesktop.blackImage(width: 119, height: 81)))
        #expect(try !size.accepts(SampleDesktop.blackImage(width: 118)))
        #expect(try !size.accepts(SampleDesktop.blackImage(width: 80, height: 120)))
        for scale: CGFloat in [0, 1, .nan, .infinity] {
            #expect(throws: CaptureFailure.unusableFrame) {
                try CaptureSize(display: screen, contentRect: screen.frame, pointPixelScale: scale)
            }
        }
        #expect(throws: CaptureFailure.unusableFrame) {
            try CaptureSize(display: screen, contentRect: .zero, pointPixelScale: 2)
        }
        #expect(throws: CaptureFailure.unusableFrame) {
            try CaptureSize(display: screen, contentRect: SampleDesktop.portrait.frame, pointPixelScale: 2)
        }
    }

    @Test func requestsNativeSRGBWithoutCursorOrAudio() throws {
        let configuration = ScreenCaptureBatch.configuration(for: try SampleDesktop.size(SampleDesktop.landscape))
        #expect(configuration.width == 120)
        #expect(configuration.height == 80)
        #expect(configuration.colorSpaceName == CGColorSpace.sRGB)
        #expect(configuration.pixelFormat == kCVPixelFormatType_32BGRA)
        #expect(configuration.captureResolution == .best)
        #expect(!configuration.showsCursor)
        #expect(!configuration.capturesAudio)
        if #available(macOS 15, *) {
            #expect(!configuration.captureMicrophone)
            #expect(configuration.captureDynamicRange == .SDR)
        }
    }

    @Test func waitsForBothDisplaysAndPairsByIdentifierEvenForBlackScreens() throws {
        var results = [Result<FrozenFrames, CaptureFailure>]()
        let batch = ScreenCaptureBatch(layout: SampleDesktop.layout) { results.append($0) }
        let vertical = try SampleDesktop.size(SampleDesktop.portrait)
        let horizontal = try SampleDesktop.size(SampleDesktop.landscape)
        batch.receive(displayID: SampleDesktop.secondary, requested: vertical,
                      image: try SampleDesktop.blackImage(width: 40, height: 60), error: nil)
        #expect(results.isEmpty)
        batch.receive(displayID: SampleDesktop.primary, requested: horizontal,
                      image: try SampleDesktop.blackImage(), error: nil)
        batch.receive(displayID: SampleDesktop.primary, requested: horizontal, image: nil, error: nil)
        #expect(results.count == 1)
        let frames = try #require(results.first).get()
        #expect(frames[SampleDesktop.primary]?.width == 120)
        #expect(frames[SampleDesktop.secondary]?.width == 40)
    }

    @Test func wrongMissingOrDuplicateScreenInvalidatesWholeBatch() throws {
        let horizontal = try SampleDesktop.size(SampleDesktop.landscape)
        for id in [SampleDesktop.primary, SampleDesktop.secondary, kCGNullDirectDisplay] {
            var failures = [CaptureFailure]()
            let batch = ScreenCaptureBatch(layout: SampleDesktop.layout) {
                if case .failure(let failure) = $0 { failures.append(failure) }
            }
            let image = try SampleDesktop.blackImage()
            batch.receive(displayID: SampleDesktop.primary, requested: horizontal, image: image, error: nil)
            batch.receive(displayID: id, requested: horizontal, image: image, error: nil)
            batch.receive(displayID: id, requested: horizontal, image: nil, error: nil)
            #expect(failures == [.unusableFrame])
        }
    }

    @Test func distinguishesAuthorizationEntitlementsAndServiceFailures() {
        func failure(_ code: SCStreamError.Code, domain: String = SCStreamErrorDomain) -> CaptureFailure {
            CaptureFailure(NSError(domain: domain, code: code.rawValue))
        }
        #expect(failure(.userDeclined) == .permissionDenied)
        #expect(failure(.missingEntitlements) == .missingEntitlements)
        #expect(failure(.failedToStart) == .unusableFrame)
        #expect(failure(.userDeclined, domain: NSCocoaErrorDomain) == .unusableFrame)
    }

    @Test func changesInvalidateMappingExceptForSafeArea() {
        let original = SampleDesktop.landscape
        let layout = [SampleDesktop.primary: original]
        func matches(frame: CGRect? = nil, scale: CGFloat? = nil, rotation: Double? = nil,
                     profile: Data? = nil, safeArea: CGRect? = nil) -> Bool {
            let screen = DisplayGeometry(
                frame: frame ?? original.frame, scale: scale ?? original.scale,
                rotation: rotation ?? original.rotation, colorProfile: profile ?? original.colorProfile,
                safeArea: safeArea ?? original.safeArea
            )
            return DisplayGeometry.hasSameMapping(layout, [SampleDesktop.primary: screen])
        }
        #expect(matches(safeArea: original.frame.insetBy(dx: 1, dy: 1)))
        #expect(!matches(frame: original.frame.offsetBy(dx: 1, dy: 0)))
        #expect(!matches(scale: 1))
        #expect(!matches(rotation: 180))
        #expect(!matches(profile: Data([9])))
        #expect(!DisplayGeometry.hasSameMapping(layout, [SampleDesktop.secondary: original]))
        #expect(!DisplayGeometry.hasSameMapping(layout, SampleDesktop.layout))
        #expect(!DisplayGeometry.hasSameMapping([:], [:]))
    }
}
