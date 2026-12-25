import AppKit

@MainActor
struct ScreenRecordingAccess {
    let defaults: UserDefaults
    let preflight: () -> Bool
    let request: () -> Void
    let openSettings: () -> Bool

    init(
        defaults: UserDefaults = .standard,
        preflight: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
        request: @escaping () -> Void = { _ = CGRequestScreenCaptureAccess() },
        openSettings: @escaping () -> Bool = {
            guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            else { return false }
            return NSWorkspace.shared.open(url)
        }
    ) {
        self.defaults = defaults
        self.preflight = preflight
        self.request = request
        self.openSettings = openSettings
    }

    // 只记录是否已经做过授权引导，授权状态每次向系统查询。
    var hasGuided: Bool {
        get { defaults.bool(forKey: "hasGuidedScreenRecording") }
        nonmutating set { defaults.set(newValue, forKey: "hasGuidedScreenRecording") }
    }
}
