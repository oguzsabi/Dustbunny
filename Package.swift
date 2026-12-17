// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Dustbunny",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DustbunnyCore"),
        // What the root helper decides and does (phase 35), and the names and requests the app shares with it.
        .target(name: "DustbunnyHelperKit", dependencies: ["DustbunnyCore"]),
        // The root helper itself, put in the app as Contents/Helpers/Dustbunny by scripts/build-app.sh.
        .executableTarget(name: "DustbunnyHelper", dependencies: ["DustbunnyHelperKit"]),
        .target(name: "DustbunnySensors", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "Dustbunny", dependencies: ["DustbunnyCore", "DustbunnySensors", "DustbunnyHelperKit"]),
        .executableTarget(name: "sensor-probe", dependencies: ["DustbunnySensors"], path: "Tools/sensor-probe"),
        .testTarget(name: "DustbunnyCoreTests", dependencies: ["DustbunnyCore"]),
        .testTarget(name: "MonitorTests", dependencies: ["Dustbunny"]),
        .testTarget(name: "HelperTests", dependencies: ["DustbunnyHelperKit", "DustbunnyCore"]),
    ]
)
