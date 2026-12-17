import Compression
import CryptoKit
import Foundation

/// One retained snapshot. Paths are vault-relative. The commit message is a fixed
/// template, so a title never enters Git metadata.
public nonisolated struct VaultGitSnapshot: Sendable, Equatable {
    public var files: [VaultGitFile]
    public var committedAt: Date

    public init(files: [VaultGitFile], committedAt: Date) {
        self.files = files
        self.committedAt = committedAt
    }
}

public nonisolated struct VaultGitFile: Sendable, Equatable {
    public var path: String
    public var bytes: Data

    public init(path: String, bytes: Data) {
        self.path = path
        self.bytes = bytes
    }
}

/// The bare repository bytes. Nothing here touches the disk.
public nonisolated struct VaultGitRepository: Sendable, Equatable {
    public var head: Data
    public var branch: Data
    public var commit: String
    public var pack: Data
    public var index: Data

    public init(head: Data, branch: Data, commit: String, pack: Data, index: Data) {
        self.head = head
        self.branch = branch
        self.commit = commit
        self.pack = pack
        self.index = index
    }

    /// `pack-<checksum>.pack`, where the checksum is the pack trailer.
    public var packFileName: String {
        let trailer = pack.suffix(20)
        return "pack-\(VaultGitPack.hex(Data(trailer))).pack"
    }
}

public nonisolated enum VaultGitPackError: Error, Equatable {
    case emptyHistory
    case duplicatePath
    case collision
    case compressionFailed
}

/// A version-2 pack and idx for eligible retained snapshots. The caller decides
/// which history is eligible. This writer does not read the library or start Git.
public nonisolated enum VaultGitPack {
    /// Oldest snapshot first. The last commit is HEAD.
    public static func repository(_ versions: [VaultGitSnapshot]) throws -> VaultGitRepository {
        guard !versions.isEmpty else { throw VaultGitPackError.emptyHistory }
        let builder = Builder()
        var parent: Data?
        var head = Data()
        for (index, version) in versions.enumerated() {
            let tree = try builder.tree(version.files)
            let commit = try builder.commit(tree: tree, parent: parent, at: version.committedAt, number: index + 1)
            parent = commit
            head = commit
        }
        let packed = try builder.packed()
        let commit = hex(head)
        return VaultGitRepository(
            head: Data("ref: refs/heads/main\n".utf8),
            branch: Data("\(commit)\n".utf8),
            commit: commit,
            pack: packed.pack,
            index: packed.index)
    }

    static func hex(_ bytes: Data) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private final class Builder {
        private struct Object {
            var type: String
            var code: UInt8
            var content: Data
        }

        private var objects: [Data: Object] = [:]
        private var order: [Data] = []

        func tree(_ files: [VaultGitFile]) throws -> Data {
            let root = Folder()
            for file in files {
                let parts = try VaultPathPolicy.components(file.path)
                guard parts.allSatisfy(VaultNameAllocator.isPortable) else { throw VaultPathError.invalidPath }
                let blob = try store(type: "blob", code: 3, content: file.bytes)
                try root.insert(parts, blob: blob)
            }
            return try root.identifier(in: self)
        }

        func commit(tree: Data, parent: Data?, at date: Date, number: Int) throws -> Data {
            let stamp = Int64(date.timeIntervalSince1970)
            let who = "Halo <history@halo.invalid> \(stamp) +0000"
            var text = "tree \(VaultGitPack.hex(tree))\n"
            if let parent { text += "parent \(VaultGitPack.hex(parent))\n" }
            text += "author \(who)\ncommitter \(who)\n\nRecorded version \(number)\n"
            return try store(type: "commit", code: 1, content: Data(text.utf8))
        }

        func packed() throws -> (pack: Data, index: Data) {
            var pack = Data("PACK".utf8)
            pack.append(uint32(2))
            pack.append(uint32(UInt32(order.count)))
            var records: [(id: Data, crc: UInt32, offset: UInt64)] = []
            for id in order {
                guard let object = objects[id] else { throw VaultGitPackError.collision }
                let offset = UInt64(pack.count)
                var slice = typeAndSize(code: object.code, size: object.content.count)
                slice.append(try zlib(object.content))
                records.append((id, CRC32.hash(slice), offset))
                pack.append(slice)
            }
            let checksum = Data(Insecure.SHA1.hash(data: pack))
            pack.append(checksum)
            return (pack, index(records, packChecksum: checksum))
        }

        fileprivate func store(type: String, code: UInt8, content: Data) throws -> Data {
            var header = Data("\(type) \(content.count)\0".utf8)
            header.append(content)
            let id = Data(Insecure.SHA1.hash(data: header))
            if let existing = objects[id] {
                guard existing.type == type, existing.content == content else { throw VaultGitPackError.collision }
                return id
            }
            objects[id] = Object(type: type, code: code, content: content)
            order.append(id)
            return id
        }
    }

    private final class Folder {
        var files: [String: Data] = [:]
        var folders: [String: Folder] = [:]

        func insert(_ parts: [String], blob: Data) throws {
            guard let name = parts.first else { throw VaultGitPackError.duplicatePath }
            if parts.count == 1 {
                guard folders[name] == nil, files[name] == nil else { throw VaultGitPackError.duplicatePath }
                files[name] = blob
                return
            }
            guard files[name] == nil else { throw VaultGitPackError.duplicatePath }
            let child = folders[name] ?? Folder()
            folders[name] = child
            try child.insert(Array(parts.dropFirst()), blob: blob)
        }

        func identifier(in builder: Builder) throws -> Data {
            var entries: [(name: String, id: Data, directory: Bool)] = []
            for (name, blob) in files { entries.append((name, blob, false)) }
            for (name, folder) in folders {
                entries.append((name, try folder.identifier(in: builder), true))
            }
            entries.sort { lhs, rhs in
                var left = Data(lhs.name.utf8)
                var right = Data(rhs.name.utf8)
                if lhs.directory { left.append(0x2F) }
                if rhs.directory { right.append(0x2F) }
                return left.lexicographicallyPrecedes(right)
            }
            var content = Data()
            for entry in entries {
                let mode = entry.directory ? "40000" : "100644"
                content.append(Data("\(mode) \(entry.name)".utf8))
                content.append(0)
                content.append(entry.id)
            }
            return try builder.store(type: "tree", code: 2, content: content)
        }
    }
}

private nonisolated func uint32(_ value: UInt32) -> Data {
    var big = value.bigEndian
    return withUnsafeBytes(of: &big) { Data($0) }
}

private nonisolated func uint64(_ value: UInt64) -> Data {
    var big = value.bigEndian
    return withUnsafeBytes(of: &big) { Data($0) }
}

private nonisolated func typeAndSize(code: UInt8, size: Int) -> Data {
    var size = size
    var bytes: [UInt8] = []
    var first = (code & 0x07) << 4 | UInt8(size & 0x0F)
    size >>= 4
    if size > 0 { first |= 0x80 }
    bytes.append(first)
    while size > 0 {
        var byte = UInt8(size & 0x7F)
        size >>= 7
        if size > 0 { byte |= 0x80 }
        bytes.append(byte)
    }
    return Data(bytes)
}

private nonisolated func zlib(_ source: Data) throws -> Data {
    let raw: Data
    if source.isEmpty {
        raw = Data([0x03, 0x00])
    } else {
        raw = try deflate(source)
    }
    var wrapped = Data([0x78, 0x9C])
    wrapped.append(raw)
    var sum = adler32(source).bigEndian
    withUnsafeBytes(of: &sum) { wrapped.append(contentsOf: $0) }
    return wrapped
}

private nonisolated func deflate(_ source: Data) throws -> Data {
    var capacity = source.count + 64
    for _ in 0..<12 {
        var destination = Data(count: capacity)
        let written = destination.withUnsafeMutableBytes { dst -> Int in
            source.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstBase.assumingMemoryBound(to: UInt8.self), capacity,
                    srcBase.assumingMemoryBound(to: UInt8.self), source.count, nil, COMPRESSION_ZLIB)
            }
        }
        if written > 0 { return destination.prefix(written) }
        capacity *= 2
    }
    throw VaultGitPackError.compressionFailed
}

private nonisolated func adler32(_ data: Data) -> UInt32 {
    var a: UInt32 = 1
    var b: UInt32 = 0
    for byte in data {
        a = (a + UInt32(byte)) % 65521
        b = (b + a) % 65521
    }
    return (b << 16) | a
}

private nonisolated enum CRC32 {
    static func hash(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask: UInt32 = (crc & 1) == 0 ? 0 : 0xFFFF_FFFF
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }
}

private nonisolated func index(_ records: [(id: Data, crc: UInt32, offset: UInt64)], packChecksum: Data) -> Data {
    let sorted = records.sorted { $0.id.lexicographicallyPrecedes($1.id) }
    var counts = [Int](repeating: 0, count: 256)
    for record in sorted { counts[Int(record.id[0])] += 1 }
    var running = 0
    var body = Data([0xFF, 0x74, 0x4F, 0x63])
    body.append(uint32(2))
    for count in counts {
        running += count
        body.append(uint32(UInt32(running)))
    }
    for record in sorted { body.append(record.id) }
    for record in sorted { body.append(uint32(record.crc)) }
    var large: [UInt64] = []
    for record in sorted {
        if record.offset < 0x8000_0000 {
            body.append(uint32(UInt32(record.offset)))
        } else {
            body.append(uint32(0x8000_0000 | UInt32(large.count)))
            large.append(record.offset)
        }
    }
    for offset in large { body.append(uint64(offset)) }
    body.append(packChecksum)
    body.append(Data(Insecure.SHA1.hash(data: body)))
    return body
}

extension VaultGitPack {
    nonisolated static func entryHeader(code: UInt8, size: Int) -> Data {
        typeAndSize(code: code, size: size)
    }
}
