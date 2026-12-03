// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloPlatform",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloPlatform", targets: ["HaloPlatform"])
    ],
    dependencies: [
        .package(path: "../HaloCore")
    ],
    targets: [
        .target(
            name: "HaloPlatform",
            dependencies: ["HaloCore"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloPlatformTests",
            dependencies: ["HaloPlatform", "HaloCore"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
