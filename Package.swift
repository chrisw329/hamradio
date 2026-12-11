// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RadioCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "RadioDSP", targets: ["RadioDSP"]),
    ],
    targets: [
        .target(name: "RadioDSP"),
        .testTarget(name: "RadioDSPTests", dependencies: ["RadioDSP"]),
    ],
    cLanguageStandard: .c11
)
