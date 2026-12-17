// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Dustbunny",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DustbunnyCore"),
        // What the root helper decides and does (phase 35). Nothing uses it yet.
        .target(name: "DustbunnyHelperKit", dependencies: ["DustbunnyCore"]),
        .target(name: "DustbunnySensors", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "Dustbunny", dependencies: ["DustbunnyCore", "DustbunnySensors"]),
        .executableTarget(name: "sensor-probe", dependencies: ["DustbunnySensors"], path: "Tools/sensor-probe"),
        .testTarget(name: "DustbunnyCoreTests", dependencies: ["DustbunnyCore"]),
        .testTarget(name: "MonitorTests", dependencies: ["Dustbunny"]),
        .testTarget(name: "HelperTests", dependencies: ["DustbunnyHelperKit", "DustbunnyCore"]),
    ]
)
