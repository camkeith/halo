// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HaloNotes",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HaloNotes", targets: ["HaloNotes"])
    ],
    dependencies: [
        .package(path: "../HaloCore"),
        .package(url: "https://github.com/swiftlang/swift-markdown", exact: "0.9.0"),
        .package(url: "https://github.com/swiftlang/swift-cmark", exact: "0.9.0"),
    ],
    targets: [
        .target(
            name: "HaloNotes",
            dependencies: [
                "HaloCore",
                .product(name: "Markdown", package: "swift-markdown"),
            ],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "HaloNotesTests",
            dependencies: [
                "HaloNotes",
                .product(name: "Markdown", package: "swift-markdown"),
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
