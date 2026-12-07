// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloCore", targets: ["HaloCore"]),
        // The cleanup harness types; linked only by HaloCoreTests and HaloSpeechEngineTests, never by an app target.
        .library(name: "HaloCleanupEval", targets: ["HaloCleanupEval"]),
    ],
    targets: [
        .target(
            name: "HaloCore",
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .target(
            name: "HaloCleanupEval",
            dependencies: ["HaloCore"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloCoreTests",
            dependencies: ["HaloCore", "HaloCleanupEval"],
            exclude: ["Fixtures"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
