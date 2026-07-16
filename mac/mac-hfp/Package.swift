// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "mac-hfp",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "mac-hfp", path: "Sources/mac-hfp")
    ]
)
