// swift-tools-version: 6.2
import PackageDescription

// Keep these defines identical to GRDBSQLite in Vendor/GRDB/Package.swift (design.md D1).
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
    name: "SQLCipher",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "CSQLCipher", targets: ["CSQLCipher"])
    ],
    targets: [
        .target(
            name: "CSQLCipher",
            path: ".",
            sources: ["sqlite3.c"],
            publicHeadersPath: "include",
            cSettings: cipherDefines + [
                .headerSearchPath("include")
            ],
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
            ]
        )
    ]
)
