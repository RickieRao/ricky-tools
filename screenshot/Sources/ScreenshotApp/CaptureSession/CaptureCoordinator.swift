import AppKit

enum CapturePrompt: Equatable {
    case explainAccess
    case needsAccess(settingsFailed: Bool)
    case captureFailed
    case missingEntitlements

    enum Response {
        case requestAccess, openSettings, recheck, retry, cancel
    }
}

@MainActor
protocol CaptureInterface: AnyObject {
    func prepareForCapture()
    func show(_ prompt: CapturePrompt, respond: @escaping (CapturePrompt.Response) -> Void)
    func closePrompt()
    func present(frames: FrozenFrames, onFinish: @escaping @MainActor (ViewfinderResult) -> Void) throws
    func dismiss()
    func waitForWriteOnDisplayChange() -> Bool
    func showMessage(_ text: String)
}

@MainActor
extension CaptureInterface {
    func waitForWriteOnDisplayChange() -> Bool { false }
}

@MainActor
final class CaptureCoordinator: NSObject {
    enum Source { case menu, hotKey }
    private enum Phase: Equatable {
        case idle, checking, prompting(CapturePrompt, UUID), freezing(UUID), viewfinder(UUID), finishing
    }

    private let access: ScreenRecordingAccess
    private let interface: CaptureInterface
    private let readLayout: @MainActor () -> DisplayLayout
    private let capture: (ScreenCaptureBatch) -> Void
    private let timeout: Duration
    private var phase = Phase.idle
    private(set) var source: Source?
    private var restoreFocus: (() -> Void)?
    private var waitingForReturn = false
    private var layout = DisplayLayout()
    private var batch: ScreenCaptureBatch?
    private var timer: Task<Void, Never>?
    private var endCaptureTiming: (@Sendable () -> Void)?

    var isBusy: Bool { phase != .idle }

    init(
        access: ScreenRecordingAccess, interface: CaptureInterface,
        readLayout: @escaping @MainActor () -> DisplayLayout = DisplayGeometry.currentLayout,
        timeout: Duration = .seconds(3),
        capture: @escaping (ScreenCaptureBatch) -> Void = { $0.start() }
    ) {
        self.access = access
        self.interface = interface
        self.readLayout = readLayout
        self.timeout = timeout
        self.capture = capture
    }

    func begin(from source: Source, restoreFocus: @escaping () -> Void) {
        guard !isBusy else { return }
        self.source = source
        self.restoreFocus = restoreFocus
        checkAccess()
    }

    private func checkAccess(waitForSystemReturn: Bool = false) {
        phase = .checking
        waitingForReturn = false
        interface.closePrompt()
        if access.preflight() {
            freeze()
        } else if access.hasGuided {
            waitingForReturn = waitForSystemReturn
            show(.needsAccess(settingsFailed: false))
        } else {
            show(.explainAccess)
        }
    }

    private func show(_ prompt: CapturePrompt) {
        let id = UUID()
        phase = .prompting(prompt, id)
        interface.show(prompt) { [weak self] response in
            guard let self, phase == .prompting(prompt, id) else { return }
            switch response {
            case .requestAccess:
                phase = .checking
                interface.closePrompt()
                access.hasGuided = true
                if !access.preflight() { access.request() }
                if phase == .checking { checkAccess(waitForSystemReturn: true) }
            case .openSettings:
                waitingForReturn = true
                if !access.openSettings() {
                    waitingForReturn = false
                    show(.needsAccess(settingsFailed: true))
                }
            case .recheck, .retry:
                checkAccess()
            case .cancel:
                finish()
            }
        }
    }

    func applicationResignedActive() {
        if case .prompting(.needsAccess, _) = phase { waitingForReturn = true }
    }

    func applicationBecameActive() {
        guard waitingForReturn, case .prompting(.needsAccess, _) = phase else { return }
        waitingForReturn = false
        if access.preflight() { checkAccess() }
    }

    // 系统取图可能稍后才返回。等待期间用户主动切到别的应用时，不再激活取景窗口。
    func externalApplicationChanged() {
        if case .freezing = phase {
            restoreFocus = nil
            finish()
        }
    }

    private func freeze() {
        endCaptureTiming = CaptureTiming.begin("Freeze to overlay")
        interface.prepareForCapture()
        layout = readLayout()
        guard !layout.isEmpty else {
            recover(.captureFailed)
            return
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        let id = UUID()
        phase = .freezing(id)
        let request = ScreenCaptureBatch(layout: layout) { [weak self] result in
            self?.received(result, id: id)
        }
        batch = request
        // 不和系统请求放在同一个任务组里，超时不必等待不可取消的系统回调。
        timer = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.received(.failure(.unusableFrame), id: id)
        }
        capture(request)
    }

    private func received(_ result: Result<FrozenFrames, CaptureFailure>, id: UUID) {
        guard phase == .freezing(id) else { return }
        stopBatch()
        guard DisplayGeometry.hasSameMapping(layout, readLayout()) else {
            endForDisplayChange()
            return
        }
        let granted = access.preflight()
        switch result {
        case .failure(.missingEntitlements):
            recover(.missingEntitlements)
        case .failure(.permissionDenied):
            recover(.needsAccess(settingsFailed: false))
        case _ where !granted:
            recover(.needsAccess(settingsFailed: false))
        case .failure:
            recover(.captureFailed)
        case .success(let frames):
            phase = .viewfinder(id)
            do {
                try interface.present(frames: frames) { [weak self] result in
                    guard let self, phase == .viewfinder(id) else { return }
                    finish(message: result.message)
                }
                stopTiming()
            } catch {
                interface.dismiss()
                recover(.captureFailed)
            }
        }
    }

    private func stopTiming() {
        endCaptureTiming?()
        endCaptureTiming = nil
    }

    private func recover(_ prompt: CapturePrompt) {
        stopTiming()
        stopObservingLayout()
        show(prompt)
    }

    @objc func screenParametersChanged() {
        guard !layout.isEmpty, !DisplayGeometry.hasSameMapping(layout, readLayout()) else { return }
        endForDisplayChange()
    }

    private func endForDisplayChange() {
        if interface.waitForWriteOnDisplayChange() { return }
        finish(message: "显示器设置已更改，请重新截图")
    }

    private func stopBatch() {
        timer?.cancel()
        timer = nil
        batch = nil
    }

    private func stopObservingLayout() {
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        layout.removeAll()
    }

    func cancel() { finish() }

    private func finish(message: String? = nil) {
        guard isBusy, phase != .finishing else { return }
        phase = .finishing
        stopTiming()
        waitingForReturn = false
        stopBatch()
        stopObservingLayout()
        interface.closePrompt()
        interface.dismiss()
        restoreFocus?()
        restoreFocus = nil
        source = nil
        phase = .idle
        if let message { interface.showMessage(message) }
    }
}
