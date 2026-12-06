import Foundation
import GRDB

@testable import HaloData

struct StoreFixture {
    let support: URL
    let root: URL
    let keys: MemoryKeyStore

    init() {
        support = FileManager.default.temporaryDirectory.appending(
            path: "halo-data-\(UUID().uuidString)", directoryHint: .isDirectory)
        root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        keys = MemoryKeyStore()
    }

    func store() -> LocalStore {
        LocalStore(root: root, keys: keys)
    }

    func remove() {
        try? FileManager.default.removeItem(at: support)
    }

    var databaseURL: URL { root.appending(path: "halo.db") }
    var recoveryURL: URL { root.appending(path: "recovery.bin") }
}

func decryptedPages(_ store: LocalStore) async throws -> [Data] {
    try await store.withDatabase { db in
        try Data.fetchAll(db, sql: "SELECT data FROM sqlite_dbpage WHERE schema = 'main'")
    }
}

func contains(_ needle: Data, in pages: [Data]) -> Bool {
    pages.contains { $0.range(of: needle) != nil }
}

func mode(of url: URL) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

func repoRoot() -> URL {
    var url = URL(filePath: #filePath).deletingLastPathComponent()
    while url.path != "/" {
        if FileManager.default.fileExists(atPath: url.appending(path: "project.yml").path) { return url }
        url.deleteLastPathComponent()
    }
    return URL(filePath: #filePath)
}

enum RawKeyLiteral {
    static func make(_ key: Data, quoted: Bool) -> Data {
        var buffer = Data(count: quoted ? 67 : 66)
        buffer[0] = UInt8(ascii: "x")
        buffer[1] = UInt8(ascii: "'")
        let digits = Array("0123456789abcdef".utf8)
        for index in 0..<32 {
            let byte = key[index]
            buffer[2 + index * 2] = digits[Int(byte >> 4)]
            buffer[3 + index * 2] = digits[Int(byte & 0x0F)]
        }
        if quoted { buffer[66] = UInt8(ascii: "'") }
        return buffer
    }
}
