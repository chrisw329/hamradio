// swift-tools-version: 6.2
// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "RadioCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "RadioDSP", targets: ["RadioDSP"]),
        .library(name: "RadioNNR", targets: ["RadioNNR"]),
        .library(name: "RadioEngine", targets: ["RadioEngine"]),
        .executable(name: "radiodsp-cli", targets: ["radiodsp-cli"]),
        .executable(name: "radiomonitor-cli", targets: ["radiomonitor-cli"]),
    ],
    targets: [
        .target(name: "RadioDSP"),
        .testTarget(name: "RadioDSPTests", dependencies: ["RadioDSP"]),
        .target(name: "RadioAudioIO", dependencies: ["RadioDSP"],
                linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox")]),
        .target(name: "RadioEngine", dependencies: ["RadioDSP", "RadioAudioIO", "RadioNNR"]),
        .executableTarget(name: "radiodsp-cli", dependencies: ["RadioEngine", "RadioDSP", "RadioNNR"]),
        .executableTarget(name: "radiomonitor-cli", dependencies: ["RadioEngine"]),
        .testTarget(name: "RadioEngineTests", dependencies: ["RadioEngine", "RadioDSP", "RadioAudioIO"]),
        // WDSP 2.11 (GPL), built from the verbatim copy with the flags of
        // Vendor/wdsp/CMakeLists.txt's non-Windows branch. -O3 keeps it fast in
        // debug builds too. FFTW is linked statically: the app carries no
        // Homebrew dylib.
        .target(
            name: "CWDSP",
            path: "Vendor",
            exclude: ["wdsp/upstream/snoop.c", "wdsp/upstream/main.c"],
            sources: ["wdsp/upstream", "wdsp/port/wdsp_port.c", "wdsp_main.c"],
            publicHeadersPath: "wdsp/include",
            cSettings: [
                .headerSearchPath("wdsp/upstream"),
                .headerSearchPath("wdsp/port/include"),
                .unsafeFlags(["-std=gnu11", "-O3", "-w", "-include", "wdsp_port.h"]),
            ],
            linkerSettings: [.unsafeFlags(["/opt/homebrew/lib/libfftw3.a"])]
        ),
        // GPL-3.0-or-later: NNR as an rdsp_nr_engine.
        .target(name: "RadioNNR", dependencies: ["CWDSP", "RadioDSP"],
                cSettings: [.unsafeFlags(["-O3"])]),
        .testTarget(name: "RadioNNRTests", dependencies: ["RadioNNR", "RadioDSP"]),
    ],
    cLanguageStandard: .c11
)
