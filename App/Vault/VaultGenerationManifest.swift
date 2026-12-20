import CryptoKit
import Foundation

/// One file Halo wrote into a vault generation. The path is relative to that generation.
nonisolated struct VaultManifestEntry: Sendable, Equatable {
    var path: String
    var kind: Kind
    var byteCount: Int
    var sha256: String

    enum Kind: String, Sendable, Equatable {
        case note
        case attachment
        case history
        case table
        case metadata
    }

    static func make(path: String, bytes: Data) -> VaultManifestEntry {
        make(path: path, byteCount: bytes.count, digest: SHA256.hash(data: bytes))
    }

    static func make(path: String, byteCount: Int, digest: SHA256Digest) -> VaultManifestEntry {
        let kind: Kind
        if path == VaultSnapshotWriter.historyDirectory || path.hasPrefix(VaultSnapshotWriter.historyDirectory + "/") {
            kind = .history
        } else if path == VaultGenerationManifest.fileName || path == "export.json" {
            kind = .metadata
        } else if path.hasSuffix(".jsonl") {
            kind = .table
        } else if path.lowercased().hasSuffix(".md") {
            kind = .note
        } else {
            kind = .attachment
        }
        return VaultManifestEntry(
            path: path, kind: kind, byteCount: byteCount, sha256: Self.hex(digest))
    }

    private static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// The list of files in one generation. It does not include itself, and it does not grant
/// permission to open a path that fails the vault path policy.
nonisolated struct VaultGenerationManifest: Sendable, Equatable {
    static let fileName = "halo-manifest"
    var entries: [VaultManifestEntry]

    init(entries: [VaultManifestEntry]) {
        self.entries = entries.sorted { $0.path < $1.path }
    }

    func encode() -> Data {
        var lines = ["halo-manifest 1"]
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            lines.append("\(entry.path)\t\(entry.kind.rawValue)\t\(entry.byteCount)\t\(entry.sha256)")
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    static func decode(_ data: Data) throws -> VaultGenerationManifest {
        guard let text = String(data: data, encoding: .utf8) else { throw VaultPathError.invalidPath }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first == "halo-manifest 1" else { throw VaultPathError.invalidPath }
        lines.removeFirst()
        if lines.last?.isEmpty == true { lines.removeLast() }
        var entries: [VaultManifestEntry] = []
        var seen: Set<String> = []
        for line in lines {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4, let kind = VaultManifestEntry.Kind(rawValue: fields[1]) else {
                throw VaultPathError.invalidPath
            }
            let path = fields[0]
            let parts = try VaultPathPolicy.components(path)
            guard parts.allSatisfy(VaultNameAllocator.isPortable), seen.insert(path).inserted else {
                throw VaultPathError.invalidPath
            }
            guard let byteCount = Int(fields[2]), byteCount >= 0, fields[2] == String(byteCount) else {
                throw VaultPathError.invalidPath
            }
            guard fields[3].count == 64, fields[3].allSatisfy(\.isHexDigit) else { throw VaultPathError.invalidPath }
            entries.append(VaultManifestEntry(path: path, kind: kind, byteCount: byteCount, sha256: fields[3]))
        }
        return VaultGenerationManifest(entries: entries)
    }

    /// Paths from `previous` that the new generation no longer contains and whose current bytes
    /// still match that manifest. A changed file is a conflict and is not retired. A path in neither
    /// manifest is not Halo's to remove.
    static func retirement(
        previous: VaultGenerationManifest, next: VaultGenerationManifest, bytesAt: (String) -> Data?
    ) -> (retire: [String], conflicts: [String]) {
        let kept = Set(next.entries.map(\.path))
        var retire: [String] = []
        var conflicts: [String] = []
        for entry in previous.entries where !kept.contains(entry.path) {
            guard let bytes = bytesAt(entry.path) else {
                retire.append(entry.path)
                continue
            }
            let current = VaultManifestEntry.make(path: entry.path, bytes: bytes)
            if current.byteCount == entry.byteCount, current.sha256 == entry.sha256 {
                retire.append(entry.path)
            } else {
                conflicts.append(entry.path)
            }
        }
        return (retire, conflicts)
    }
}
