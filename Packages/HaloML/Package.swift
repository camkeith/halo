// swift-tools-version: 6.2
// Build this package only with xcodebuild (make build): MLX's Metal library is not built by `swift build`.
// mlx-swift is pinned exactly because 0.31.5 and later need swift-tools 6.3 (Xcode 27).
// FluidAudio's traits stay off: the speech engine uses only ASR, which no trait gates.
import PackageDescription

let package = Package(
    name: "HaloML",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloLLMEngine", targets: ["HaloLLMEngine"]),
        .library(name: "HaloSpeechEngine", targets: ["HaloSpeechEngine"]),
    ],
    dependencies: [
        .package(path: "../HaloCore"),
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.31.4"),
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.5", traits: []),
        .package(path: "Vendor/LlamaCPU"),
    ],
    targets: [
        .target(
            name: "HaloLLMEngine",
            dependencies: [.product(name: "MLX", package: "mlx-swift")],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .target(
            name: "HaloSpeechEngine",
            dependencies: [
                .product(name: "HaloCore", package: "HaloCore"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "CLlama", package: "LlamaCPU"),
            ],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloSpeechEngineTests",
            dependencies: [
                "HaloSpeechEngine",
                .product(name: "HaloCore", package: "HaloCore"),
                .product(name: "HaloCleanupEval", package: "HaloCore"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "CLlama", package: "LlamaCPU"),
            ],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloLLMEngineTests",
            dependencies: ["HaloLLMEngine"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
