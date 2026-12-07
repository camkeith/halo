// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloUI",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloUI", targets: ["HaloUI"])
    ],
    dependencies: [
        .package(path: "../HaloNotes")
    ],
    targets: [
        .target(
            name: "HaloUI",
            dependencies: ["HaloNotes"],
            resources: [.copy("Resources/Fonts"), .copy("Resources/Brand"), .copy("Resources/Glyphs")],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloUITests",
            dependencies: ["HaloUI"],
            exclude: ["IslandSnapshots"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
