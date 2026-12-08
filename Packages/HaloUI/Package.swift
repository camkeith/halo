// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloUI",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloUI", targets: ["HaloUI"])
    ],
    dependencies: [
        // Test-only: the calendar layout suites run TimeGridLayout with HaloCore's real CalendarTimeRules. The HaloUI
        // library itself has no package dependencies (add-calendar-views D4).
        .package(path: "../HaloCore")
    ],
    targets: [
        .target(
            name: "HaloUI",
            resources: [.copy("Resources/Fonts"), .copy("Resources/Brand"), .copy("Resources/Glyphs")],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloUITests",
            dependencies: ["HaloUI", "HaloCore"],
            exclude: ["IslandSnapshots"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
