// swift-tools-version: 5.9
// The single source of truth for what gets compiled: every .swift file under Sources/<Target>
// is built (no hand-maintained file list). build.sh wraps `swift build` (universal
// arm64 + x86_64); `swift test` runs the WandCore unit tests.

import PackageDescription

let package = Package(
    name: "Wand",
    platforms: [.macOS(.v11)],
    products: [
        .executable(name: "Wand", targets: ["Wand"]),
        .executable(name: "WandLoginHelper", targets: ["WandLoginHelper"]),
    ],
    targets: [
        // App sources live in Sources/Wand (not the repo root): a root-path target would make
        // SwiftPM scan build outputs like ./Wand and Wand.app (whose .lproj breaks the build).
        .executableTarget(
            name: "Wand",
            dependencies: ["WandCore", "CMultitouchSupport"],
            path: "Sources/Wand",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                // MultitouchSupport is private; its module map links it, this finds it.
                .unsafeFlags(["-F/System/Library/PrivateFrameworks"]),
            ]
        ),
        // FEAT-03: the macOS 11–12 login item. Bundled at Wand.app/Contents/Library/LoginItems,
        // signed on its own; it only launches Wand.
        .executableTarget(
            name: "WandLoginHelper",
            path: "Sources/WandLoginHelper",
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        // Private framework header exposed as a Clang module (replaces the bridging header).
        .systemLibrary(
            name: "CMultitouchSupport",
            path: "Sources/CMultitouchSupport"
        ),
        // Pure logic with no AppKit / IOKit / private-framework dependency, so it is unit-testable.
        .target(
            name: "WandCore",
            path: "Sources/WandCore"
        ),
        .testTarget(
            name: "WandCoreTests",
            dependencies: ["WandCore"],
            path: "Tests/WandCoreTests"
        ),
    ]
)
