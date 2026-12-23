// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloModels",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloModels", targets: ["HaloModels"])
    ],
    dependencies: [
        .package(path: "../HaloCore"),
        .package(url: "https://github.com/huggingface/swift-huggingface.git", exact: "1.0.1"),
    ],
    targets: [
        .target(
            name: "HaloModels",
            dependencies: [
                "HaloCore",
                .product(name: "HuggingFace", package: "swift-huggingface"),
            ],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloModelsTests",
            dependencies: [
                "HaloModels",
                "HaloCore",
                .product(name: "HuggingFace", package: "swift-huggingface"),
            ],
            exclude: ["Fixtures"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
