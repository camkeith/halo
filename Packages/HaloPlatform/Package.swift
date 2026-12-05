// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloPlatform",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloPlatform", targets: ["HaloPlatform"])
    ],
    dependencies: [
        .package(path: "../HaloCore"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "3.1.0"),
    ],
    targets: [
        .target(
            name: "HaloPlatform",
            dependencies: [
                "HaloCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
            ],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .executableTarget(
            name: "insbench",
            dependencies: ["HaloPlatform"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloPlatformTests",
            dependencies: ["HaloPlatform", "HaloCore"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
