// swift-tools-version: 6.2
// Build this package only with xcodebuild (make build): MLX's Metal library is not built by `swift build`.
// mlx-swift 0.33 needs swift-tools 6.3 (Xcode 27). mlx-swift-lm is pinned to a commit on main because no release has
// qwen4_moe yet (#870); move to the first release that contains it (upgrade-llm-engine D1). Its default trait, an
// adapter for Apple's FoundationModels, stays off.
// swift-transformers supplies only the Tokenizers product, built from a local verified folder; its Hub target
// is linked through Tokenizers but never called (lint guard 6). swift-jinja is imported directly so chat
// templates get ordered Jinja.Value dictionaries.
// FluidAudio takes only its Diarizer trait (offline speaker separation, add-meeting-speakers D1); its TTS and
// NemoTextProcessing traits stay off.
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
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.1"),
        .package(
            url: "https://github.com/ml-explore/mlx-swift-lm", revision: "3e0795833ee882be42b8291e979a27e868f7ab9a",
            traits: []),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
        .package(url: "https://github.com/huggingface/swift-jinja", exact: "3.3.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.5", traits: ["Diarizer"]),
        .package(path: "Vendor/LlamaCPU"),
    ],
    targets: [
        .target(
            name: "HaloLLMEngine",
            dependencies: [
                .product(name: "HaloCore", package: "HaloCore"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "Jinja", package: "swift-jinja"),
            ],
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
            ],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloLLMEngineTests",
            dependencies: [
                "HaloLLMEngine",
                .product(name: "HaloCore", package: "HaloCore"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "Jinja", package: "swift-jinja"),
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
