import AppKit

typealias DisplayLayout = [CGDirectDisplayID: DisplayGeometry]
typealias FrozenFrames = [CGDirectDisplayID: CGImage]

struct DisplayGeometry: Equatable {
    let frame: CGRect
    let scale: CGFloat
    let rotation: Double
    let colorProfile: Data?
    let safeArea: CGRect

    // 只使用 AppKit 的逻辑桌面。镜像组的额外物理输出不会产生新的请求。
    @MainActor static func currentLayout() -> DisplayLayout {
        var layout = DisplayLayout()
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  number.uint32Value != kCGNullDirectDisplay else { return [:] }
            let displayID = number.uint32Value
            let insets = screen.safeAreaInsets
            let frame = screen.frame
            let geometry = DisplayGeometry(
                frame: frame, scale: screen.backingScaleFactor, rotation: CGDisplayRotation(displayID),
                colorProfile: screen.colorSpace?.iccProfileData,
                safeArea: CGRect(x: insets.left, y: insets.top, width: frame.width - insets.left - insets.right,
                                 height: frame.height - insets.top - insets.bottom)
            )
            if let existing = layout[displayID], existing != geometry { return [:] }
            layout[displayID] = geometry
        }
        return layout
    }

    static func hasSameMapping(_ first: DisplayLayout, _ second: DisplayLayout) -> Bool {
        !first.isEmpty && first.count == second.count && first.allSatisfy { id, original in
            guard let current = second[id] else { return false }
            return current.frame == original.frame && current.scale == original.scale
                && current.rotation == original.rotation && current.colorProfile == original.colorProfile
        }
    }

    func coversDesktop(width: Int, height: Int) -> Bool {
        scale > 0 && frame.size.width > 0 && frame.size.height > 0 &&
            abs(CGFloat(width) - frame.width * scale) <= 1 && abs(CGFloat(height) - frame.height * scale) <= 1
    }
}

struct CaptureSize: Equatable {
    let width: Int
    let height: Int

    init(display: DisplayGeometry, contentRect: CGRect, pointPixelScale: CGFloat) throws {
        guard contentRect.size.width > 0, contentRect.size.height > 0, pointPixelScale > 0,
              let width = Int(exactly: (contentRect.width * pointPixelScale).rounded()),
              let height = Int(exactly: (contentRect.height * pointPixelScale).rounded()),
              width > 0, height > 0,
              abs(contentRect.width - display.frame.width) * display.scale <= 1,
              abs(contentRect.height - display.frame.height) * display.scale <= 1,
              display.coversDesktop(width: width, height: height)
        else { throw CaptureFailure.unusableFrame }
        self.width = width
        self.height = height
    }

    func accepts(_ image: CGImage) -> Bool {
        image.width > 0 && image.height > 0 && !image.isMask
            && abs(image.width - width) <= 1 && abs(image.height - height) <= 1
    }
}
