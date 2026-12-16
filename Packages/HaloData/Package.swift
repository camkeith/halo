// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloData",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloData", targets: ["HaloData"])
    ],
    dependencies: [
        .package(path: "../HaloCore"),
        .package(path: "Vendor/GRDB"),
    ],
    targets: [
        .target(
            name: "HaloData",
            dependencies: [
                "HaloCore",
                .product(name: "GRDB", package: "GRDB"),
            ],
            resources: [
                .copy("Migrations")
            ],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloDataTests",
            dependencies: [
                "HaloData",
                "HaloCore",
                .product(name: "GRDB", package: "GRDB"),
            ],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
