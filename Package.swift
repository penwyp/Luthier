// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Luthier",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KeyboardKit", targets: ["KeyboardKit"]),
        .library(name: "HIDTransport", targets: ["HIDTransport"]),
        .library(name: "DriverASUSRog", targets: ["DriverASUSRog"]),
        .library(name: "DriverVgn", targets: ["DriverVgn"]),
        .library(name: "DriverSimulated", targets: ["DriverSimulated"]),
        .library(name: "DriverGenericMac", targets: ["DriverGenericMac"]),
        .library(name: "DriverRegistry", targets: ["DriverRegistry"]),
        .library(name: "LightingEngine", targets: ["LightingEngine"]),
        .library(name: "OledStudio", targets: ["OledStudio"]),
        .library(name: "MacRemap", targets: ["MacRemap"]),
        .executable(name: "LuthierApp", targets: ["LuthierApp"]),
        .library(name: "StateStore", targets: ["StateStore"]),
        .executable(name: "kbctl", targets: ["kbctl"]),
    ],
    targets: [
        .target(name: "KeyboardKit", resources: [.copy("Resources/Templates")]),
        .target(name: "HIDTransport", dependencies: ["KeyboardKit"], linkerSettings: [
            .linkedFramework("IOKit", .when(platforms: [.macOS])),
        ]),
        .target(name: "StateStore", dependencies: ["KeyboardKit"]),
        .target(name: "DriverASUSRog", dependencies: ["KeyboardKit", "HIDTransport", "StateStore"]),
        .target(name: "DriverVgn", dependencies: ["KeyboardKit", "HIDTransport", "StateStore"]),
        .target(name: "DriverSimulated", dependencies: ["KeyboardKit", "HIDTransport"]),
        .target(name: "DriverGenericMac", dependencies: ["KeyboardKit"], linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "DriverRegistry", dependencies: [
            "KeyboardKit", "HIDTransport", "DriverASUSRog", "DriverVgn", "DriverSimulated", "DriverGenericMac", "StateStore",
        ]),
        .target(name: "LightingEngine", dependencies: ["KeyboardKit"]),
        .target(name: "OledStudio", dependencies: ["KeyboardKit"], linkerSettings: [
            .linkedFramework("ImageIO"), .linkedFramework("AVFoundation"), .linkedFramework("AppKit"),
        ]),
        .target(name: "MacRemap", dependencies: ["KeyboardKit"], linkerSettings: [
            .linkedFramework("ApplicationServices"), .linkedFramework("AppKit"),
            .linkedFramework("Carbon"), .linkedFramework("IOKit"),
        ]),
        .executableTarget(name: "LuthierApp", dependencies: [
            "KeyboardKit", "HIDTransport", "DriverRegistry", "DriverSimulated", "StateStore", "LightingEngine", "OledStudio", "MacRemap",
        ], resources: [.copy("Resources/AppIcons"), .copy("Resources/Typing")]),
        .testTarget(name: "AppTests", dependencies: [
            "LuthierApp", "KeyboardKit", "HIDTransport", "DriverASUSRog", "DriverGenericMac", "DriverSimulated", "LightingEngine", "MacRemap", "OledStudio",
        ]),
        .testTarget(name: "EngineTests", dependencies: ["KeyboardKit", "DriverSimulated", "LightingEngine", "OledStudio", "MacRemap"]),
        .executableTarget(name: "kbctl", dependencies: ["DriverRegistry", "DriverSimulated", "HIDTransport", "KeyboardKit"]),
        .testTarget(name: "TemplateTests", dependencies: ["KeyboardKit"]),
        .testTarget(name: "PolicyTests", dependencies: ["KeyboardKit", "HIDTransport", "DriverASUSRog"]),
        .testTarget(name: "ProtocolTests", dependencies: [
            "KeyboardKit", "LightingEngine", "HIDTransport", "DriverASUSRog", "DriverVgn", "DriverRegistry", "StateStore",
        ]),
        .testTarget(name: "SimulatorTests", dependencies: ["KeyboardKit", "DriverRegistry", "DriverSimulated", "StateStore"]),
    ]
)
