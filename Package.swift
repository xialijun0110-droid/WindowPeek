// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WindowPeek",
    platforms: [.macOS(.v14)],
    targets: [
        // 打包脚本共用此处的官方地址和校验和。
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628"
        ),
        .executableTarget(name: "WindowPeek", dependencies: ["Sparkle"], resources: [.copy("SettingsArt")]),
        .testTarget(name: "WindowPeekTests", dependencies: ["WindowPeek"])
    ],
    swiftLanguageModes: [.v5]
)
