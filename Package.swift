// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RadioCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "RadioDSP", targets: ["RadioDSP"]),
        .executable(name: "radiodsp-cli", targets: ["radiodsp-cli"]),
        .executable(name: "radiomonitor-cli", targets: ["radiomonitor-cli"]),
    ],
    targets: [
        .target(name: "RadioDSP"),
        .testTarget(name: "RadioDSPTests", dependencies: ["RadioDSP"]),
        .target(name: "RadioAudioIO", dependencies: ["RadioDSP"],
                linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox")]),
        .target(name: "RadioEngine", dependencies: ["RadioDSP", "RadioAudioIO"]),
        .executableTarget(name: "radiodsp-cli", dependencies: ["RadioEngine", "RadioDSP"]),
        .executableTarget(name: "radiomonitor-cli", dependencies: ["RadioEngine"]),
        .testTarget(name: "RadioEngineTests", dependencies: ["RadioEngine", "RadioDSP", "RadioAudioIO"]),
    ],
    cLanguageStandard: .c11
)
