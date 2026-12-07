// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloCore", targets: ["HaloCore"])
    ],
    targets: [
        .target(
            name: "HaloCore",
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloCoreTests",
            dependencies: ["HaloCore"],
            exclude: ["Fixtures"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
