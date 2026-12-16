import CryptoKit
import Foundation
import HaloNotes

/// The current Obsidian snapshot using the vault's portable names. This does not open a
/// destination, write a file, or include history.
enum VaultObsidianExport {
    static func files(_ notes: [VaultExportNote]) throws -> [VaultExportFile] {
        var allocator = Allocator()
        return try VaultMarkdownExport.files(notes) { allocator.allocate($0, $1, $2) }
    }

    static func plan(_ notes: [VaultExportNote]) throws -> VaultMarkdownExport.Plan {
        var allocator = Allocator()
        return try VaultMarkdownExport.plan(notes) { allocator.allocate($0, $1, $2) }
    }

    private struct Allocator {
        private var parents: [String: VaultNameAllocator] = [:]

        mutating func allocate(_ parent: String, _ proposed: String, _ identity: String) -> String {
            var allocator = parents[parent] ?? VaultNameAllocator()
            let readable = String(proposed.map { "[]#|".contains($0) ? "-" : $0 })
            let name = allocator.allocate(readable, id: stableID(identity))
            parents[parent] = allocator
            return name
        }
    }

    private static func stableID(_ text: String) -> UUID {
        if let existing = UUID(uuidString: text) { return existing }
        let digest = Array(SHA256.hash(data: Data(text.utf8)))
        return UUID(
            uuid: (
                digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
            ))
    }
}
