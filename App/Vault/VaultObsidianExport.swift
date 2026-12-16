import CryptoKit
import Foundation
import HaloNotes

/// The current Obsidian snapshot using the vault's portable names. This does not open a
/// destination, write a file, or include history.
enum VaultObsidianExport {
    static func files(_ notes: [VaultExportNote]) throws -> [VaultExportFile] {
        var allocators: [String: VaultNameAllocator] = [:]
        return try VaultMarkdownExport.files(notes) { parent, proposed, identity in
            var allocator = allocators[parent] ?? VaultNameAllocator()
            let file = allocator.allocate(proposed, id: stableID(identity))
            allocators[parent] = allocator
            return file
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
