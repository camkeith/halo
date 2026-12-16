import CryptoKit
import Darwin
import Foundation
import HaloNotes

/// Read-only input to import review. Each accepted path is bound to the bytes read from the picked root.
nonisolated struct VaultSourceReview: Sendable {
    let preparation: VaultPreparation
    let digests: [String: Data]

    static func prepare(in root: VaultRoot, taken: Set<String>, byteBudget: Int) throws -> VaultSourceReview {
        guard byteBudget >= 0 else { throw VaultPathError.invalidPath }
        let inventory = try root.scan()
        let plan = VaultImportPlanner.plan(files: inventory.files, directories: inventory.directories)
        var remaining = byteBudget
        var loaded: [String: Data] = [:]
        var digests: [String: Data] = [:]
        var oversized: Set<String> = []
        var unavailable: Set<String> = []

        func bytesAt(_ path: String) throws -> Data? {
            try Task.checkCancellation()
            if let cached = loaded[path] { return cached }
            if oversized.contains(path) || unavailable.contains(path) { return nil }
            do {
                let limit = min(remaining, VaultImportPlanner.noteByteLimit)
                let file = try root.withReadableFile(path) { try read($0, limit: limit) }
                loaded[path] = file.bytes
                digests[path] = file.digest
                remaining -= file.bytes.count
                return file.bytes
            } catch is CancellationError {
                throw CancellationError()
            } catch ReadError.tooLarge {
                oversized.insert(path)
                return nil
            } catch {
                unavailable.insert(path)
                return nil
            }
        }

        for path in plan.notes { _ = try bytesAt(path) }
        var preparation = try VaultImportPlanner.prepare(
            listing: inventory.files, directories: inventory.directories, noteBytes: loaded, taken: taken,
            attachmentBytes: bytesAt)
        preparation.opaque = try preparation.opaque.filter { try bytesAt($0) != nil }
        preparation.oversized = oversized.sorted()
        preparation.unreadable.removeAll { oversized.contains($0) }
        preparation.skipped = Set(preparation.skipped).union(inventory.skipped).union(unavailable).sorted()
        let accepted = Set(preparation.notes.map(\.path))
            .union(preparation.attachments.map(\.path)).union(preparation.opaque)
        try Task.checkCancellation()
        return VaultSourceReview(preparation: preparation, digests: digests.filter { accepted.contains($0.key) })
    }

    private enum ReadError: Error { case tooLarge }

    private static func read(_ fd: Int32, limit: Int) throws -> (bytes: Data, digest: Data) {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw VaultPathError.io }
        guard info.st_size >= 0, info.st_size <= limit else { throw ReadError.tooLarge }
        let expected = Int(info.st_size)
        var bytes = Data()
        var hash = SHA256()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            try Task.checkCancellation()
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 {
                guard bytes.count == expected else { throw VaultPathError.io }
                return (bytes, Data(hash.finalize()))
            }
            guard count > 0, count <= expected - bytes.count else { throw VaultPathError.io }
            chunk.withUnsafeBytes { buffer in
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer.prefix(count)))
            }
            bytes.append(contentsOf: chunk.prefix(count))
        }
    }
}
