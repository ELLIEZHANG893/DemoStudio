// swift-tools-version:6.0
import PackageDescription

// Swift 5 language mode is the default here, which keeps the ScreenCaptureKit delegate
// callbacks usable without fighting strict concurrency checking.
let package = Package(
    name: "DemoStudio",
    platforms: [
        // pointPixelScale / contentRect on SCContentFilter require macOS 14.
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "DemoStudio",
            path: "Sources/DemoStudio"
        )
    ]
)
