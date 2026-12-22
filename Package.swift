// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OpenBanter",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "OpenBanter",
            path: "Sources/OpenBanter",
            swiftSettings: [.unsafeFlags(["-swift-version", "5"])]
        )
    ]
)
