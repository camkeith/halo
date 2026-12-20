import CryptoKit
import Darwin
import Foundation
import HaloCore
import zlib

/// A single-use pack for a private generation. On any error the caller discards the generation.
/// The anonymous spool has no pathname to publish, even if the export is interrupted.
actor VaultGitWriter {
    enum Change: Sendable {
        case put(path: String, bytes: Data)
        case remove(path: String)
    }

    private nonisolated final class Folder {
        var files: [String: Data] = [:]
        var folders: [String: Folder] = [:]
        var names: [String: String] = [:]
        var cached: Data?
        var dirty = true
    }

    private struct Record {
        let witness: Data
        let offset: UInt64
        let crc: UInt32
        let depth: Int
    }

    private let staging: VaultRoot
    private let admitPackWork: @Sendable () -> ContinuousClock.Instant?
    private let waitForWork: @Sendable () async throws -> Void
    private let output: FileHandle
    private let input: FileHandle
    private let root = Folder()
    private var paths: Set<String> = []
    private var records: [Data: Record] = [:]
    private var buckets = Array(repeating: [Data](), count: 256)
    private var bases: [Data: Data] = [:]
    private var cacheBytes = 0
    private var offset: UInt64 = 12
    private var parent: Data?
    private var number = 0
    private var available = true
    private static let chunk = 32_768
    private static let maxObject = 100_000_000
    private static let packDirectory = "History.git/objects/pack"

    init(
        staging: VaultRoot, admitPackWork: @escaping @Sendable () -> ContinuousClock.Instant? = { .now },
        waitForWork: @escaping @Sendable () async throws -> Void
    ) throws {
        self.staging = staging
        self.admitPackWork = admitPackWork
        self.waitForWork = waitForWork
        let name = "git-spool-" + UUID().uuidString
        output = try staging.withNewFile(name, Self.duplicate)
        input = try staging.withReadableFile(name, Self.duplicate)
        var a = stat()
        var b = stat()
        guard fstat(output.fileDescriptor, &a) == 0, fstat(input.fileDescriptor, &b) == 0,
            a.st_dev == b.st_dev, a.st_ino == b.st_ino
        else { throw VaultPathError.io }
        try staging.removeRegularFile(name)
    }

    private static func duplicate(_ fd: Int32) throws -> FileHandle {
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { throw VaultPathError.io }
        return FileHandle(fileDescriptor: copy, closeOnDealloc: true)
    }

    private func checkpoint() async throws {
        try Task.checkCancellation()
        try await waitForWork()
        try Task.checkCancellation()
    }

    /// An idle check can finish before the writer resumes. Sample admission on the writer
    /// immediately before the synchronous unit, then do the work after the admission lock is released.
    private func packUnit<Value>(
        file: String = #fileID, line: Int = #line, _ body: () throws -> Value
    ) async throws -> Value {
        while true {
            try Task.checkCancellation()
            if let admission = admitPackWork() {
                return try VaultWorkTrace.measure(startingAt: admission, file: file, line: line, body)
            }
            try await checkpoint()
        }
    }

    /// Reject overlapping submissions, including reentrancy during a guard pause.
    private func begin() throws {
        guard available else { throw VaultPathError.io }
        available = false
    }

    func commit(changes: [Change], at date: Date, skipUnchanged: Bool = false) async throws {
        try begin()
        try await checkpoint()
        var changed = Set<String>()
        let previous = root.cached
        for change in changes {
            let path: String
            let content: Data?
            switch change {
            case .put(let name, let bytes): (path, content) = (name, bytes)
            case .remove(let name): (path, content) = (name, nil)
            }
            guard changed.insert(path).inserted else { throw VaultGitPackError.duplicatePath }
            try await update(path, content: content)
        }
        try await recordCommit(at: date, skipping: skipUnchanged ? previous : nil)
        available = true
    }

    /// Read the exact staged Markdown and assets. Undo, or a current note without retained history,
    /// can make this tree different from the final chronological version.
    func reconcileCurrent(paths current: [String], at date: Date) async throws {
        try begin()
        try await checkpoint()
        let previous = root.cached
        var wanted = Set<String>()
        for path in current {
            guard wanted.insert(path).inserted else { throw VaultGitPackError.duplicatePath }
        }
        for path in paths where !wanted.contains(path) { try await update(path, content: nil) }
        for path in current {
            try await checkpoint()
            let source = try staging.withReadableFile(path, Self.duplicate)
            defer { try? source.close() }
            var content = Data()
            while let next = try source.read(upToCount: Self.chunk), !next.isEmpty {
                try await checkpoint()
                guard content.count <= Self.maxObject - next.count else { throw VaultPathError.io }
                content.append(next)
            }
            try await update(path, content: content)
        }
        try await recordCommit(at: date, skipping: previous)
        available = true
    }

    private func update(_ path: String, content: Data?) async throws {
        try await checkpoint()
        let parts = try VaultPathPolicy.components(path)
        guard parts.count <= 64, let name = parts.last, parts.allSatisfy(VaultNameAllocator.isPortable),
            let first = parts.first, !["history.git", "halo-manifest"].contains(VaultPathPolicy.key(first))
        else { throw VaultPathError.invalidPath }
        var folder = root
        var parents: [(Folder, String)] = []
        for part in parts.dropLast() {
            let key = VaultPathPolicy.key(part)
            guard folder.files[part] == nil, folder.names[key].map({ $0 == part }) ?? true else {
                throw VaultGitPackError.duplicatePath
            }
            parents.append((folder, part))
            let child = folder.folders[part] ?? Folder()
            folder.folders[part] = child
            folder.names[key] = part
            folder = child
        }
        let key = VaultPathPolicy.key(name)
        guard folder.folders[name] == nil, folder.names[key].map({ $0 == name }) ?? true else {
            throw VaultGitPackError.duplicatePath
        }
        if let content {
            let id = try await store(type: "blob", code: 3, content: content, base: folder.files[name])
            if folder.files[name] == id { return }
            folder.files[name] = id
            folder.names[key] = name
            paths.insert(path)
        } else {
            guard folder.files.removeValue(forKey: name) != nil else { throw VaultPathError.invalidPath }
            folder.names.removeValue(forKey: key)
            paths.remove(path)
        }
        folder.dirty = true
        for (ancestor, part) in parents.reversed() {
            if folder.names.isEmpty {
                ancestor.folders.removeValue(forKey: part)
                ancestor.names.removeValue(forKey: VaultPathPolicy.key(part))
            }
            ancestor.dirty = true
            folder = ancestor
        }
    }

    private func tree(_ folder: Folder) async throws -> Data {
        if !folder.dirty, let cached = folder.cached { return cached }
        try await checkpoint()
        let names = folder.names.values.map { folder.folders[$0] == nil ? $0 : $0 + "/" }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var bytes = Data()
        for (index, entry) in names.enumerated() {
            if index.isMultiple(of: 256) { try await checkpoint() }
            if let blob = folder.files[entry] {
                bytes.append(contentsOf: "100644 \(entry)\0".utf8)
                bytes.append(blob)
            } else {
                let name = String(entry.dropLast())
                guard let child = folder.folders[name] else { throw VaultPathError.io }
                bytes.append(contentsOf: "40000 \(name)\0".utf8)
                bytes.append(try await tree(child))
            }
        }
        let id = try await store(type: "tree", code: 2, content: bytes, base: folder.cached)
        folder.cached = id
        folder.dirty = false
        return id
    }

    private func recordCommit(at date: Date, skipping previous: Data?) async throws {
        let id = try await tree(root)
        guard id != previous else { return }
        guard let stamp = Int64(exactly: date.timeIntervalSince1970.rounded(.towardZero)) else {
            throw VaultPathError.io
        }
        number += 1
        let who = "Halo <history@halo.invalid> \(stamp) +0000"
        var text = "tree \(VaultGitPack.hex(id))\n"
        if let parent { text += "parent \(VaultGitPack.hex(parent))\n" }
        text += "author \(who)\ncommitter \(who)\n\nRecorded version \(number)\n"
        parent = try await store(type: "commit", code: 1, content: Data(text.utf8), base: nil)
    }
}

extension VaultGitWriter {
    private func store(type: String, code: UInt8, content: Data, base: Data?) async throws -> Data {
        guard content.count <= Self.maxObject else { throw VaultPathError.io }
        let prefix = Data("\(type) \(content.count)\0".utf8)
        var sha = Insecure.SHA1()
        var witness = SHA256()
        sha.update(data: prefix)
        witness.update(data: prefix)
        for start in stride(from: content.startIndex, to: content.endIndex, by: Self.chunk) {
            try await checkpoint()
            let block = content[start..<min(start + Self.chunk, content.endIndex)]
            sha.update(data: block)
            witness.update(data: block)
        }
        let id = Data(sha.finalize())
        let digest = Data(witness.finalize())
        if let existing = records[id] {
            guard existing.witness == digest else { throw VaultGitPackError.collision }
            return id
        }
        guard records.count < 1_000_000 else { throw VaultPathError.io }
        let start = offset
        var header = VaultGitPack.entryHeader(code: code, size: content.count)
        var payload = content
        var depth = 0
        if let base, let prior = records[base], prior.depth < 16, let source = bases[base],
            let delta = Self.delta(source, content)
        {
            payload = delta
            header = VaultGitPack.entryHeader(code: 6, size: delta.count)
            header.append(Self.distance(start - prior.offset))
            depth = prior.depth + 1
        }
        var crc: uLong = 0
        try await append(header, crc: &crc)
        try await compress(payload, crc: &crc)
        records[id] = Record(witness: digest, offset: start, crc: UInt32(crc), depth: depth)
        buckets[Int(id[0])].append(id)
        // Deltas are optional. Evict in bulk instead of retaining every old blob or tree.
        if code != 1 && (128...Self.chunk).contains(content.count) {
            if cacheBytes + content.count > 16 * 1024 * 1024 {
                bases.removeAll()
                cacheBytes = 0
            }
            bases[id] = Data(content)
            cacheBytes += content.count
        }
        return id
    }

    private func append(_ data: Data, crc: inout uLong) async throws {
        guard offset + UInt64(data.count) <= 64 * 1024 * 1024 * 1024 else { throw VaultPathError.io }
        try await packUnit {
            crc = data.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)) }
            try output.write(contentsOf: data)
            offset += UInt64(data.count)
        }
        VaultWorkTrace.count(.packBytes, by: data.count)
    }

    /// The z_stream must stay at a stable address across suspension. Neither buffer escapes its closure.
    private func compress(_ data: Data, crc: inout uLong) async throws {
        let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        stream.initialize(to: z_stream())
        defer {
            stream.deinitialize(count: 1)
            stream.deallocate()
        }
        guard deflateInit_(stream, Z_DEFAULT_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw VaultGitPackError.compressionFailed }
        defer { deflateEnd(stream) }
        var buffer = Data(count: Self.chunk)
        var position = data.startIndex
        while true {
            try await checkpoint()
            let count = min(data.endIndex - position, Self.chunk)
            let final = position + count == data.endIndex
            let status = try await packUnit {
                buffer.withUnsafeMutableBytes { destination in
                    data.withUnsafeBytes { source -> Int32 in
                        stream.pointee.next_in = UnsafeMutablePointer(
                            mutating: source.bindMemory(to: Bytef.self).baseAddress?.advanced(
                                by: position - data.startIndex))
                        stream.pointee.avail_in = uInt(count)
                        stream.pointee.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                        stream.pointee.avail_out = uInt(Self.chunk)
                        defer {
                            stream.pointee.next_in = nil
                            stream.pointee.next_out = nil
                        }
                        return deflate(stream, final ? Z_FINISH : Z_NO_FLUSH)
                    }
                }
            }
            guard status == Z_OK || status == Z_STREAM_END else { throw VaultGitPackError.compressionFailed }
            position += count - Int(stream.pointee.avail_in)
            let written = Self.chunk - Int(stream.pointee.avail_out)
            if written > 0 { try await append(buffer.prefix(written), crc: &crc) }
            if status == Z_STREAM_END { return }
        }
    }

    /// Git OFS_DELTA stores a backwards distance in a biased big-endian base-128 encoding.
    private static func distance(_ amount: UInt64) -> Data {
        var rest = amount
        var bytes = [UInt8(rest & 127)]
        while rest >= 128 {
            rest = (rest >> 7) - 1
            bytes.append(UInt8(rest & 127) | 128)
        }
        return Data(bytes.reversed())
    }

    /// Restrict both objects to one CPU unit. The two-byte offsets and lengths then suffice.
    private static func delta(_ old: Data, _ new: Data) -> Data? {
        guard (128...chunk).contains(new.count) else { return nil }
        let limit = min(old.count, new.count)
        var prefix = 0
        var suffix = 0
        while prefix < limit && old[old.startIndex + prefix] == new[new.startIndex + prefix] { prefix += 1 }
        while suffix < limit - prefix && old[old.endIndex - suffix - 1] == new[new.endIndex - suffix - 1] {
            suffix += 1
        }
        guard prefix + suffix > new.count / 2 else { return nil }
        var bytes = Data()
        for size in [old.count, new.count] {
            var remaining = size
            while remaining >= 128 {
                bytes.append(UInt8(remaining & 127) | 128)
                remaining >>= 7
            }
            bytes.append(UInt8(remaining))
        }
        func copy(_ start: Int, _ length: Int) {
            guard length > 0 else { return }
            bytes.append(0xB3)
            bytes.append(UInt8(start & 255))
            bytes.append(UInt8(start >> 8))
            bytes.append(UInt8(length & 255))
            bytes.append(UInt8(length >> 8))
        }
        copy(0, prefix)
        let end = new.endIndex - suffix
        for start in stride(from: new.startIndex + prefix, to: end, by: 127) {
            let stop = min(start + 127, end)
            bytes.append(UInt8(stop - start))
            bytes.append(new[start..<stop])
        }
        copy(old.count - suffix, suffix)
        return bytes
    }
}

extension VaultGitWriter {
    @discardableResult
    func finish() async throws -> String {
        try begin()
        defer {
            try? input.close()
            try? output.close()
        }
        guard let parent else { throw VaultGitPackError.emptyHistory }
        try await checkpoint()
        bases.removeAll()
        let checksum = try await replay(into: nil)
        for path in [
            "History.git", "History.git/refs", "History.git/refs/heads", "History.git/objects", Self.packDirectory,
        ] {
            try staging.makeDirectory(path)
        }
        let stem = Self.packDirectory + "/pack-" + VaultGitPack.hex(checksum)
        let pack = try staging.withNewFile(stem + ".pack", Self.duplicate)
        defer { try? pack.close() }
        guard try await replay(into: pack) == checksum else { throw VaultPathError.io }
        try pack.write(contentsOf: checksum)
        try pack.synchronize()
        let index = try staging.withNewFile(stem + ".idx", Self.duplicate)
        defer { try? index.close() }
        try await writeIndex(index, checksum: checksum)
        try await checkpoint()
        let head = VaultGitPack.hex(parent)
        for (path, value) in [("HEAD", "ref: refs/heads/main\n"), ("refs/heads/main", head + "\n")] {
            let file = try staging.withNewFile("History.git/" + path, Self.duplicate)
            defer { try? file.close() }
            try file.write(contentsOf: Data(value.utf8))
            try file.synchronize()
        }
        return head
    }

    private func replay(into file: FileHandle?) async throws -> Data {
        try input.seek(toOffset: 0)
        var sha = Insecure.SHA1()
        var header = Data("PACK".utf8)
        header.appendBigEndian(UInt32(2))
        header.appendBigEndian(UInt32(records.count))
        sha.update(data: header)
        try file?.write(contentsOf: header)
        var size: UInt64 = 12
        while true {
            try await checkpoint()
            guard let block = try input.read(upToCount: Self.chunk), !block.isEmpty else { break }
            size += UInt64(block.count)
            sha.update(data: block)
            try file?.write(contentsOf: block)
        }
        guard size == offset else { throw VaultPathError.io }
        return Data(sha.finalize())
    }

    private func writeIndex(_ file: FileHandle, checksum: Data) async throws {
        var sha = Insecure.SHA1()
        var buffer = Data([0xff, 0x74, 0x4f, 0x63])
        buffer.appendBigEndian(UInt32(2))
        var count: UInt32 = 0
        for i in buckets.indices {
            try await checkpoint()
            buckets[i].sort { $0.lexicographicallyPrecedes($1) }
            count += UInt32(buckets[i].count)
            buffer.appendBigEndian(count)
        }
        enum Column: CaseIterable { case id, crc, offset, large }
        var large: UInt32 = 0
        for column in Column.allCases {
            for bucket in buckets {
                try await checkpoint()
                for id in bucket {
                    guard let record = records[id] else { throw VaultPathError.io }
                    switch column {
                    case .id: buffer.append(id)
                    case .crc: buffer.appendBigEndian(record.crc)
                    case .offset:
                        if record.offset < 0x8000_0000 {
                            buffer.appendBigEndian(UInt32(record.offset))
                        } else {
                            buffer.appendBigEndian(0x8000_0000 | large)
                            large += 1
                        }
                    case .large:
                        if record.offset >= 0x8000_0000 { buffer.appendBigEndian(record.offset) }
                    }
                    if buffer.count >= Self.chunk {
                        try await checkpoint()
                        sha.update(data: buffer)
                        try file.write(contentsOf: buffer)
                        buffer.removeAll(keepingCapacity: true)
                    }
                }
            }
        }
        buffer.append(checksum)
        sha.update(data: buffer)
        buffer.append(contentsOf: sha.finalize())
        try file.write(contentsOf: buffer)
        try file.synchronize()
    }
}

extension Data {
    fileprivate nonisolated mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
