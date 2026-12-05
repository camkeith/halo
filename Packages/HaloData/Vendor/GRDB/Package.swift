// swift-tools-version: 6.2
import PackageDescription

// Keep these defines identical to CSQLCipher in Vendor/SQLCipher/Package.swift (design.md D1).
let cipherDefines: [CSetting] = [
    .define("SQLITE_HAS_CODEC"),
    .define("SQLITE_TEMP_STORE", to: "2"),
    .define("SQLITE_EXTRA_INIT", to: "sqlcipher_extra_init"),
    .define("SQLITE_EXTRA_SHUTDOWN", to: "sqlcipher_extra_shutdown"),
    .define("SQLITE_THREADSAFE", to: "1"),
    .define("SQLITE_ENABLE_FTS5"),
    .define("SQLITE_ENABLE_SNAPSHOT"),
    .define("SQLITE_OMIT_LOAD_EXTENSION"),
    .define("SQLITE_ENABLE_DBPAGE_VTAB"),
    .define("SQLCIPHER_CRYPTO_CC"),
    .define("SQLCIPHER_OMIT_DEFAULT_LOGGING"),
    .define("NDEBUG"),
]

let package = Package(
    name: "GRDB",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "GRDB", targets: ["GRDB"])
    ],
    dependencies: [
        .package(path: "../SQLCipher")
    ],
    targets: [
        .target(
            name: "GRDBSQLite",
            dependencies: [
                .product(name: "CSQLCipher", package: "SQLCipher")
            ],
            path: "Sources/GRDBSQLite",
            publicHeadersPath: ".",
            cSettings: cipherDefines
        ),
        .target(
            name: "GRDB",
            dependencies: ["GRDBSQLite"],
            path: "GRDB",
            resources: [.copy("PrivacyInfo.xcprivacy")],
            swiftSettings: [
                .define("SQLITE_ENABLE_FTS5"),
                .define("SQLITE_ENABLE_SNAPSHOT"),
                .define("SQLITE_HAS_CODEC"),
                .define("HALO_STATIC_SQLCIPHER"),
                .enableUpcomingFeature("MemberImportVisibility"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
