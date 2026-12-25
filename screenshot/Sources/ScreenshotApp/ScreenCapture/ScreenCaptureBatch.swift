import AppKit
import ScreenCaptureKit

enum CaptureFailure: Error {
    case permissionDenied
    case missingEntitlements
    case unusableFrame

    init(_ error: Error) {
        if let failure = error as? CaptureFailure { self = failure; return }
        let error = error as NSError
        guard error.domain == SCStreamErrorDomain else { self = .unusableFrame; return }
        switch error.code {
        case SCStreamError.Code.userDeclined.rawValue: self = .permissionDenied
        case SCStreamError.Code.missingEntitlements.rawValue: self = .missingEntitlements
        default: self = .unusableFrame
        }
    }
}

// 仅协调器持有进行中的批次。系统接口不能取消时，弱引用让超时立即释放已收到的帧。
@MainActor
final class ScreenCaptureBatch {
    let layout: DisplayLayout
    private var frames = FrozenFrames()
    private var completion: ((Result<FrozenFrames, CaptureFailure>) -> Void)?

    init(layout: DisplayLayout, completion: @escaping (Result<FrozenFrames, CaptureFailure>) -> Void) {
        self.layout = layout
        self.completion = completion
    }

    func start(statusWindow: NSWindow? = nil) {
        Task { [weak self, weak statusWindow] in
            guard self != nil else { return }
            do {
                let endEnumeration = CaptureTiming.begin("Enumerate displays")
                defer { endEnumeration() }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try self?.requestFrames(content, statusWindow: statusWindow)
            } catch {
                self?.finish(.failure(CaptureFailure(error)))
            }
        }
    }

    // 只有菜单栏图标时，本进程可能不在应用清单中。此时仍须确认其他自有窗口已收起。
    static func fallbackWindowIDs(_ windows: [NSWindow], statusWindow: NSWindow?) throws -> Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for window in windows {
            let number = window.windowNumber
            // AppKit 会为同一状态项创建多个可见副本，编号超出屏幕窗口 ID 的范围。
            if window.level == .statusBar, number > Int(CGWindowID.max) { continue }
            guard !window.isVisible || window === statusWindow else { throw CaptureFailure.unusableFrame }
            if let id = CGWindowID(exactly: number), id != kCGNullWindowID { ids.insert(id) }
        }
        return ids
    }

    private func requestFrames(_ content: SCShareableContent, statusWindow: NSWindow?) throws {
        let processID = ProcessInfo.processInfo.processIdentifier
        let excluded = content.applications.filter { $0.processID == processID }
        var windows = [SCWindow]()
        if excluded.isEmpty {
            let ownIDs = try Self.fallbackWindowIDs(NSApp.windows, statusWindow: statusWindow)
            windows = content.windows.filter {
                $0.owningApplication?.processID == processID || ownIDs.contains($0.windowID)
            }
        }
        let displays = Dictionary(grouping: content.displays, by: \.displayID)
        let requests = try layout.map { id, geometry in
            guard let matching = displays[id], matching.count == 1, let display = matching.first
            else { throw CaptureFailure.unusableFrame }
            let filter = excluded.isEmpty
                ? SCContentFilter(display: display, excludingWindows: windows)
                : SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
            if #available(macOS 14.2, *) { filter.includeMenuBar = true }
            let size = try CaptureSize(
                display: geometry, contentRect: filter.contentRect, pointPixelScale: CGFloat(filter.pointPixelScale)
            )
            return (id, filter, size)
        }
        guard !requests.isEmpty else { throw CaptureFailure.unusableFrame }
        for (id, filter, size) in requests {
            let endFrame = CaptureTiming.begin("Capture display")
            SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: Self.configuration(for: size)
            ) { @Sendable [weak self] image, error in
                endFrame()
                Task { @MainActor [weak self] in
                    self?.receive(displayID: id, requested: size, image: image, error: error)
                }
            }
        }
    }

    static func configuration(for size: CaptureSize) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.captureResolution = .best
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = false
        configuration.capturesAudio = false
        if #available(macOS 15, *) {
            configuration.captureMicrophone = false
            configuration.captureDynamicRange = .SDR
        }
        return configuration
    }

    func receive(displayID: CGDirectDisplayID, requested: CaptureSize, image: CGImage?, error: Error?) {
        guard completion != nil else { return }
        if let error {
            finish(.failure(CaptureFailure(error)))
            return
        }
        guard let display = layout[displayID], frames[displayID] == nil, let image, requested.accepts(image),
              display.coversDesktop(width: image.width, height: image.height) else {
            finish(.failure(.unusableFrame))
            return
        }
        frames[displayID] = image
        if frames.count == layout.count { finish(.success(frames)) }
    }

    private func finish(_ result: Result<FrozenFrames, CaptureFailure>) {
        let callback = completion
        completion = nil
        frames.removeAll()
        callback?(result)
    }
}
