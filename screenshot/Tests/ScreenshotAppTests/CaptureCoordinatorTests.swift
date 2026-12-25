import AppKit
import ScreenCaptureKit
import Testing
@testable import ScreenshotApp

@MainActor
final class CaptureHarness: CaptureInterface {
    private let suite = "test.capture.\(UUID())"
    lazy var defaults = UserDefaults(suiteName: suite)!
    var granted = false
    var grantOnRequest = false
    var canOpenSettings = true
    var layout = [SampleDesktop.primary: SampleDesktop.landscape]
    var timeout = Duration.seconds(3)
    var requests = 0
    var openedSettings = 0
    var batches = [ScreenCaptureBatch]()
    var preparations = 0
    var prompt: CapturePrompt?
    var respond: ((CapturePrompt.Response) -> Void)?
    var throwOnPresentation = false
    var presentations = 0
    var onFinish: (@MainActor (ViewfinderResult) -> Void)?
    var focusRestored = 0
    var messages = [String]()

    lazy var access = ScreenRecordingAccess(
        defaults: defaults,
        preflight: { [unowned self] in granted },
        request: { [unowned self] in
            requests += 1
            granted = grantOnRequest
        },
        openSettings: { [unowned self] in
            openedSettings += 1
            return canOpenSettings
        }
    )
    private var activeCoordinator: CaptureCoordinator?
    var coordinator: CaptureCoordinator {
        if let activeCoordinator { return activeCoordinator }
        let instance = CaptureCoordinator(
            access: access, interface: self, readLayout: { [unowned self] in layout }, timeout: timeout,
            capture: { [unowned self] in batches.append($0) }
        )
        activeCoordinator = instance
        return instance
    }

    func start() {
        coordinator.begin(from: .hotKey) { [unowned self] in
            #expect(onFinish == nil)
            #expect(prompt == nil)
            focusRestored += 1
        }
    }

    func cleanUp() {
        activeCoordinator?.cancel()
        activeCoordinator = nil
        defaults.removePersistentDomain(forName: suite)
    }

    func deliver(_ batch: ScreenCaptureBatch? = nil, failure: SCStreamError.Code? = nil) throws {
        let request = try #require(batch ?? batches.last)
        request.receive(displayID: SampleDesktop.primary, requested: try SampleDesktop.size(SampleDesktop.landscape),
                        image: try SampleDesktop.blackImage(),
                        error: failure.map { NSError(domain: SCStreamErrorDomain, code: $0.rawValue) })
    }

    func prepareForCapture() { preparations += 1 }

    func show(_ prompt: CapturePrompt, respond: @escaping (CapturePrompt.Response) -> Void) {
        self.prompt = prompt
        self.respond = respond
    }

    func closePrompt() {
        respond = nil
        prompt = nil
    }

    func present(frames: FrozenFrames, onFinish: @escaping @MainActor (ViewfinderResult) -> Void) throws {
        if throwOnPresentation { throw CaptureFailure.unusableFrame }
        #expect(frames.count == layout.count)
        presentations += 1
        self.onFinish = onFinish
    }

    func dismiss() { onFinish = nil }
    func showMessage(_ text: String) { messages.append(text) }
}

@MainActor
struct CaptureCoordinatorTests {
    @Test func permissionPanelsFitAndDispatchWithoutOpeningAWindow() throws {
        _ = NSApplication.shared
        let prompts: [CapturePrompt] = [
            .explainAccess, .needsAccess(settingsFailed: true), .captureFailed, .missingEntitlements,
        ]
        for prompt in prompts {
            var responses = [CapturePrompt.Response]()
            let panel = CaptureWindows.makePrompt(prompt) { responses.append($0) }
            defer { panel.close() }
            let content = try #require(panel.contentView)
            content.layoutSubtreeIfNeeded()
            let stack = try #require(content.subviews.first as? NSStackView)
            let row = try #require(stack.arrangedSubviews.last as? NSStackView)
            let buttons = row.arrangedSubviews.compactMap { $0 as? NSButton }
            #expect(!panel.isVisible)
            #expect(panel.canBecomeKey)
            #expect(content.bounds.contains(stack.frame))
            #expect(!buttons.isEmpty)
            for button in buttons {
                #expect(button.frame.width > 0)
                #expect(content.bounds.contains(content.convert(button.bounds, from: button)))
                #expect(button.sendAction(button.action, to: button.target))
            }
            #expect(responses.contains(.cancel))
            if prompt == .needsAccess(settingsFailed: true) {
                #expect(responses.count == 4)
                #expect(responses.contains(.openSettings))
                #expect(responses.contains(.requestAccess))
                #expect(responses.contains(.recheck))
            }
        }
    }

    @Test func explainsOnlyOnDemandAndEntersImmediatelyAfterGrant() throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        #expect(harness.requests == 0)
        harness.grantOnRequest = true
        harness.start()
        harness.start()
        #expect(harness.prompt == .explainAccess)
        #expect(harness.requests == 0)
        #expect(harness.batches.isEmpty)
        harness.respond?(.requestAccess)
        #expect(harness.requests == 1)
        #expect(harness.prompt == nil)
        #expect(harness.batches.count == 1)
        try harness.deliver()
        #expect(harness.presentations == 1)
        harness.onFinish?(.cancelled)
        #expect(!harness.coordinator.isBusy)
        #expect(harness.messages.isEmpty)
        #expect(harness.focusRestored == 1)
    }

    @Test func deniedThenGrantedRechecksOnlyWhileWaiting() throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.start()
        harness.respond?(.requestAccess)
        #expect(harness.prompt == .needsAccess(settingsFailed: false))
        harness.canOpenSettings = false
        harness.respond?(.openSettings)
        #expect(harness.prompt == .needsAccess(settingsFailed: true))
        harness.canOpenSettings = true
        harness.respond?(.openSettings)
        #expect(harness.openedSettings == 2)
        harness.coordinator.applicationResignedActive()
        let expiredPrompt = harness.respond
        harness.respond?(.cancel)
        harness.granted = true
        harness.coordinator.applicationBecameActive()
        expiredPrompt?(.recheck)
        #expect(harness.batches.isEmpty)
        #expect(harness.focusRestored == 1)
        harness.granted = false
        harness.start()
        #expect(harness.prompt == .needsAccess(settingsFailed: false))
        #expect(harness.requests == 1)
        harness.coordinator.applicationResignedActive()
        harness.granted = true
        harness.coordinator.applicationBecameActive()
        harness.coordinator.applicationBecameActive()
        #expect(harness.prompt == nil)
        #expect(harness.batches.count == 1)
        try harness.deliver()
        #expect(harness.presentations == 1)
    }

    @Test func preflightIsRecheckedOnCompletionAndSpecificErrorsStayDistinct() throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.granted = true
        harness.start()
        harness.granted = false
        try harness.deliver()
        #expect(harness.presentations == 0)
        #expect(harness.prompt == .needsAccess(settingsFailed: false))
        harness.granted = true
        harness.respond?(.recheck)
        try harness.deliver(failure: .userDeclined)
        #expect(harness.prompt == .needsAccess(settingsFailed: false))
        harness.respond?(.recheck)
        try harness.deliver(failure: .missingEntitlements)
        #expect(harness.prompt == .missingEntitlements)
        harness.respond?(.cancel)
        #expect(harness.focusRestored == 1)
        #expect(harness.presentations == 0)
    }

    @Test func delayedGrantRechecksOnReturnFromSystemRequest() {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.start()
        harness.respond?(.requestAccess)
        harness.granted = true
        harness.coordinator.applicationBecameActive()
        #expect(harness.batches.count == 1)
        #expect(harness.prompt == nil)
    }

    @Test func switchingApplicationsDuringCaptureDoesNotStealFocus() throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.granted = true
        harness.start()
        harness.coordinator.externalApplicationChanged()
        try harness.deliver()
        #expect(!harness.coordinator.isBusy)
        #expect(harness.focusRestored == 0)
        #expect(harness.presentations == 0)
        #expect(harness.messages.isEmpty)
    }

    @Test func retriesFreshAfterSystemAndPresentationFailures() throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.granted = true
        harness.start()
        try harness.deliver(failure: .failedToStart)
        #expect(harness.prompt == .captureFailed)
        harness.start()
        #expect(harness.batches.count == 1)
        harness.respond?(.retry)
        harness.throwOnPresentation = true
        try harness.deliver()
        #expect(harness.prompt == .captureFailed)
        harness.throwOnPresentation = false
        harness.respond?(.retry)
        try harness.deliver()
        #expect(harness.presentations == 1)
        #expect(harness.batches.count == 3)
        #expect(harness.preparations == 3)
        #expect(harness.focusRestored == 0)
    }

    @Test func oneActiveSessionDiscardsStaleCompletionsAndNotifiesOnlyOnCopy() throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.granted = true
        harness.start()
        harness.start()
        try harness.deliver()
        harness.start()
        #expect(harness.batches.count == 1)
        let previous = try #require(harness.onFinish)
        previous(.colorCopied)
        previous(.colorCopied)
        harness.coordinator.cancel()
        #expect(harness.messages == ["已复制色值"])
        #expect(harness.focusRestored == 1)
        #expect(harness.coordinator.source == nil)
        harness.start()
        try harness.deliver()
        previous(.cancelled)
        #expect(harness.coordinator.isBusy)
        harness.onFinish?(.cancelled)
        #expect(!harness.coordinator.isBusy)
        #expect(harness.focusRestored == 2)
        #expect(harness.messages == ["已复制色值"])
    }

    @Test func displayChangesAbortDuringCaptureAndAfterPresentation() throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.granted = true
        harness.start()
        harness.layout = SampleDesktop.layout
        try harness.deliver()
        #expect(harness.presentations == 0)
        #expect(!harness.coordinator.isBusy)
        harness.layout = [SampleDesktop.primary: SampleDesktop.landscape]
        harness.start()
        try harness.deliver()
        harness.coordinator.screenParametersChanged()
        #expect(harness.onFinish != nil)
        harness.layout = [:]
        harness.coordinator.screenParametersChanged()
        #expect(harness.onFinish == nil)
        #expect(harness.messages == Array(repeating: "显示器设置已更改，请重新截图", count: 2))
        #expect(harness.focusRestored == 2)
        #expect(!harness.coordinator.isBusy)
    }

    @Test func timeoutDetachesOldRequestAndNeverReusesItsFrame() async throws {
        let harness = CaptureHarness()
        defer { harness.cleanUp() }
        harness.granted = true
        harness.timeout = .milliseconds(5)
        harness.start()
        let oldBatch = try #require(harness.batches.first)
        let deadline = ContinuousClock.now + .seconds(2)
        while harness.prompt == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(harness.prompt == .captureFailed)
        harness.respond?(.retry)
        #expect(harness.batches.count == 2)
        try harness.deliver(oldBatch)
        #expect(harness.presentations == 0)
        try harness.deliver()
        #expect(harness.presentations == 1)
        #expect(harness.messages.isEmpty)
    }
}
