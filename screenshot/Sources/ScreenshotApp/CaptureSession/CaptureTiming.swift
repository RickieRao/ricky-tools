import os

/// Static interval names only. No image content, user text, paths or identifiers.
enum CaptureTiming {
    private static let signposter = OSSignposter(subsystem: "local.screenshot.app", category: "Capture")

    static func begin(_ name: StaticString) -> @Sendable () -> Void {
        guard signposter.isEnabled else { return {} }
        let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
        return { signposter.endInterval(name, interval) }
    }
}
