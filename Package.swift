// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CopyVista",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "CopyVista", path: "Sources/CopyVista")
    ]
)
