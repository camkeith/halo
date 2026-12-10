// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloUI",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloUI", targets: ["HaloUI"])
    ],
    dependencies: [
        .package(path: "../HaloCore")
    ],
    targets: [
        .target(
            name: "HaloUI",
            dependencies: [.product(name: "HaloCore", package: "HaloCore")],
            resources: [.copy("Resources/Fonts"), .copy("Resources/Brand"), .copy("Resources/Glyphs")],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloUITests",
            dependencies: ["HaloUI", .product(name: "HaloCore", package: "HaloCore")],
            exclude: ["IslandSnapshots"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
