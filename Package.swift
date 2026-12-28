// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WindowPeek",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "WindowPeek"),
        .testTarget(name: "WindowPeekTests", dependencies: ["WindowPeek"])
    ],
    swiftLanguageModes: [.v5]
)
