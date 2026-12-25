// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Screenshot",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ScreenshotApp"),
        .testTarget(name: "ScreenshotAppTests", dependencies: ["ScreenshotApp"]),
    ]
)
