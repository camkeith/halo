import Darwin
import Foundation

/// Copies one prepared snapshot into a staging root. History is a separate bare repository
/// and is created only when a repository is passed. This does not publish the staging root
/// or choose a destination.
enum VaultSnapshotWriter {
    static func write(
        _ files: [(path: String, bytes: Data)], history: VaultGitRepository? = nil, into staging: VaultRoot
    ) throws {
        for file in files {
            if file.path == historyDirectory || file.path.hasPrefix(historyDirectory + "/") {
                throw VaultPathError.invalidPath
            }
        }
        for file in files.sorted(by: { $0.path < $1.path }) {
            try ensureParents(of: file.path, in: staging)
            try write(file.bytes, to: file.path, in: staging)
        }
        guard let history else { return }
        let pack = history.packFileName
        let index = pack.replacingOccurrences(of: ".pack", with: ".idx")
        let entries = [
            ("\(historyDirectory)/HEAD", history.head),
            ("\(historyDirectory)/refs/heads/main", history.branch),
            ("\(historyDirectory)/objects/pack/\(pack)", history.pack),
            ("\(historyDirectory)/objects/pack/\(index)", history.index),
        ]
        for entry in entries {
            try ensureParents(of: entry.0, in: staging)
            try write(entry.1, to: entry.0, in: staging)
        }
    }

    static let historyDirectory = "History.git"

    private static func ensureParents(of path: String, in staging: VaultRoot) throws {
        let parts = path.split(separator: "/").dropLast().map(String.init)
        var built = ""
        for part in parts {
            built = built.isEmpty ? part : built + "/" + part
            if (try? staging.inspect(built)) != nil { continue }
            try staging.makeDirectory(built)
        }
    }

    private static func write(_ bytes: Data, to path: String, in staging: VaultRoot) throws {
        try staging.withNewFile(path) { fd in
            var written = 0
            try bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                while written < bytes.count {
                    let count = Darwin.write(fd, base.advanced(by: written), bytes.count - written)
                    if count <= 0 { throw VaultPathError.io }
                    written += count
                }
            }
            if fsync(fd) != 0 { throw VaultPathError.io }
        }
    }
}
