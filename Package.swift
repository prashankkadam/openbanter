// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OpenCodeTalk",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "OpenCodeTalk",
            path: "Sources/OpenCodeTalk",
            swiftSettings: [.unsafeFlags(["-swift-version", "5"])]
        )
    ]
)
