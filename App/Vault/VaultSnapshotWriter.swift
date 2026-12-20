import Darwin
import Foundation
import HaloCore
import HaloNotes

/// Copies one prepared snapshot into a staging root. History is a separate bare repository
/// and is created only when a repository is passed. This does not publish the staging root
/// or choose a destination.
nonisolated enum VaultSnapshotWriter {
    private static let chunkSize = 65_536

    @discardableResult
    static func write(
        _ files: [(path: String, bytes: Data)], history: VaultGitRepository? = nil, into staging: VaultRoot
    ) throws -> VaultGenerationManifest {
        try Task.checkCancellation()
        for file in files {
            if reserved(file.path) { throw VaultPathError.invalidPath }
        }
        var written: [(path: String, bytes: Data)] = []
        for file in files.sorted(by: { $0.path < $1.path }) {
            try ensureParents(of: file.path, in: staging)
            try write(file.bytes, to: file.path, in: staging)
            try requireSameBytes(file.bytes, at: file.path, in: staging)
            written.append(file)
        }
        if let history {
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
                try requireSameBytes(entry.1, at: entry.0, in: staging)
                written.append(entry)
            }
        }
        let manifest = VaultGenerationManifest(
            entries: written.map { VaultManifestEntry.make(path: $0.path, bytes: $0.bytes) })
        let manifestBytes = manifest.encode()
        try write(manifestBytes, to: VaultGenerationManifest.fileName, in: staging)
        try requireSameBytes(manifestBytes, at: VaultGenerationManifest.fileName, in: staging)
        return manifest
    }

    /// Streams a single planned file into private staging, yielding between I/O units.
    static func stageFile(
        _ file: VaultExportFile, into staging: VaultRoot, waitForWork: @Sendable () async throws -> Void
    ) async throws {
        try await waitForWork()
        try Task.checkCancellation()
        guard !reserved(file.path) else { throw VaultPathError.invalidPath }
        try ensureParents(of: file.path, in: staging)
        let output = try staging.withNewFile(file.path) { fd in
            let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
            guard copy >= 0 else { throw VaultPathError.io }
            return FileHandle(fileDescriptor: copy, closeOnDealloc: true)
        }
        defer { try? output.close() }
        for offset in stride(from: file.bytes.startIndex, to: file.bytes.endIndex, by: chunkSize) {
            try await waitForWork()
            try Task.checkCancellation()
            try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                try output.write(contentsOf: file.bytes[offset..<min(offset + chunkSize, file.bytes.endIndex)])
            }
        }
        try output.synchronize()
    }

    private static func reserved(_ path: String) -> Bool {
        path == historyDirectory || path.hasPrefix(historyDirectory + "/") || path == VaultGenerationManifest.fileName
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
                    try Task.checkCancellation()
                    let count = Darwin.write(fd, base.advanced(by: written), min(bytes.count - written, chunkSize))
                    if count <= 0 { throw VaultPathError.io }
                    written += count
                }
            }
            if fsync(fd) != 0 { throw VaultPathError.io }
        }
    }

    private static func requireSameBytes(_ bytes: Data, at path: String, in staging: VaultRoot) throws {
        try staging.withReadableFile(path) { fd in
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            try bytes.withUnsafeBytes { expected in
                var offset = 0
                while true {
                    try Task.checkCancellation()
                    let count = buffer.withUnsafeMutableBytes { actual in
                        Darwin.read(fd, actual.baseAddress, actual.count)
                    }
                    if count == 0 {
                        guard offset == expected.count else { throw VaultPathError.io }
                        return
                    }
                    guard count > 0, count <= expected.count - offset, let base = expected.baseAddress else {
                        throw VaultPathError.io
                    }
                    let matches = buffer.withUnsafeBytes { actual in
                        memcmp(actual.baseAddress, base.advanced(by: offset), count) == 0
                    }
                    guard matches else { throw VaultPathError.io }
                    offset += count
                }
            }
        }
    }
}
