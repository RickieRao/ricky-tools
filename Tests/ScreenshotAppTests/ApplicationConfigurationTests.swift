import Foundation
import Testing

private func configuration(_ filename: String) throws -> [String: Any] {
    let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let data = try Data(contentsOf: project.appending(path: "Resources/\(filename)"))
    let value = try PropertyListSerialization.propertyList(from: data, format: nil)
    return try #require(value as? [String: Any])
}

@Test func startsAsMenuBarAgent() throws {
    let info = try configuration("Info.plist")
    #expect(info["LSUIElement"] as? Bool == true)
    #expect(info["LSMinimumSystemVersion"] as? String == "14.0")
}

@Test func sandboxOnlyAllowsUserSelectedFiles() throws {
    let entitlements = try configuration("ScreenshotApp.entitlements")
    #expect(entitlements as? [String: Bool] == [
        "com.apple.security.app-sandbox": true,
        "com.apple.security.files.user-selected.read-write": true,
    ])
}
