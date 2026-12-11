// swift-tools-version:5.9
// SRVCore = the pure, testable logic shared by the app and the root helper.
// The app and helper themselves are built by build.sh with swiftc (see docs/ARCHITECTURE.md).
import PackageDescription

let package = Package(
    name: "SiriRemoteVoice",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SRVCore", path: "Sources/SRVCore"),
        .testTarget(name: "SRVCoreTests", dependencies: ["SRVCore"], path: "Tests/SRVCoreTests"),
    ]
)
