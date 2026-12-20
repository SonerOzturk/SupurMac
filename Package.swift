// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SupurMac",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SupurMac", path: "Sources/SupurMac")
    ]
)
