// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Dustbunny",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DustbunnyCore"),
        .executableTarget(name: "Dustbunny", dependencies: ["DustbunnyCore"]),
        .testTarget(name: "DustbunnyCoreTests", dependencies: ["DustbunnyCore"]),
    ]
)
