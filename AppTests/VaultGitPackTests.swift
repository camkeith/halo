import Compression
import CryptoKit
import Foundation
import Testing

@testable import Halo

@Suite struct VaultGitPackTests {
    private let when = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func anEmptySnapshotIsTheEmptyTree() throws {
        let repo = try VaultGitPack.repository([VaultGitSnapshot(files: [], committedAt: when)])
        let objects = try read(repo)
        let commit = try #require(objects.first { $0.type == "commit" })
        let text = String(decoding: commit.content, as: UTF8.self)
        #expect(text.hasPrefix("tree 4b825dc642cb6eb9a060e54bf8d69288fbee4904\n"))
        #expect(text.contains("author Halo <history@halo.invalid> 1700000000 +0000\n"))
        #expect(text.hasSuffix("\n\nRecorded version 1\n"))
        #expect(repo.head == Data("ref: refs/heads/main\n".utf8))
        #expect(repo.branch == Data("\(repo.commit)\n".utf8))
        #expect(repo.commit == VaultGitPack.hex(commit.id))
    }

    @Test func aSecondVersionParentsTheFirstAndReusesABlob() throws {
        let hello = Data("Hello\n".utf8)
        let repo = try VaultGitPack.repository([
            VaultGitSnapshot(files: [VaultGitFile(path: "Notes/Plan.md", bytes: hello)], committedAt: when),
            VaultGitSnapshot(
                files: [
                    VaultGitFile(path: "Notes/Plan.md", bytes: Data("Changed\n".utf8)),
                    VaultGitFile(path: "Notes/Other.md", bytes: hello),
                ],
                committedAt: when.addingTimeInterval(60)),
        ])
        let objects = try read(repo)
        #expect(objects.filter { $0.type == "blob" }.count == 2)
        #expect(objects.filter { $0.type == "commit" }.count == 2)
        let commits = objects.filter { $0.type == "commit" }.map { String(decoding: $0.content, as: UTF8.self) }
        let first = try #require(commits.first { $0.contains("Recorded version 1\n") })
        let second = try #require(commits.first { $0.contains("Recorded version 2\n") })
        let firstID = try #require(objects.first { String(decoding: $0.content, as: UTF8.self) == first }?.id)
        #expect(second.contains("parent \(VaultGitPack.hex(firstID))\n"))
        #expect(objects.contains { $0.type == "blob" && $0.content == hello })
        let secondObject = try #require(objects.first { String(decoding: $0.content, as: UTF8.self) == second })
        #expect(repo.commit == VaultGitPack.hex(secondObject.id))
    }

    @Test func unsafeAndDuplicatePathsAreRefused() {
        #expect(throws: VaultGitPackError.emptyHistory) { try VaultGitPack.repository([]) }
        #expect(throws: VaultPathError.invalidPath) {
            try VaultGitPack.repository([
                VaultGitSnapshot(files: [VaultGitFile(path: "../Plan.md", bytes: Data())], committedAt: when)
            ])
        }
        #expect(throws: VaultPathError.invalidPath) {
            try VaultGitPack.repository([
                VaultGitSnapshot(files: [VaultGitFile(path: "Notes/.git/config", bytes: Data())], committedAt: when)
            ])
        }
        #expect(throws: VaultGitPackError.duplicatePath) {
            try VaultGitPack.repository([
                VaultGitSnapshot(
                    files: [
                        VaultGitFile(path: "Plan.md", bytes: Data("a".utf8)),
                        VaultGitFile(path: "Plan.md", bytes: Data("b".utf8)),
                    ],
                    committedAt: when)
            ])
        }
    }

    @Test func theWriterDoesNotStartGit() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Vault")
        for name in ["VaultGitPack.swift", "VaultGitWriter.swift"] {
            let text = try String(contentsOf: source.appending(path: name), encoding: .utf8)
            #expect(!text.contains("Process"))
            #expect(!text.contains("/usr/bin/git"))
        }
    }
}

private struct PackedObject {
    var type: String
    var content: Data
    var id: Data
}

private func read(_ repo: VaultGitRepository) throws -> [PackedObject] {
    let pack = [UInt8](repo.pack)
    let index = [UInt8](repo.index)
    #expect(pack.starts(with: [0x50, 0x41, 0x43, 0x4B]))
    #expect(word(pack, 4) == 2)
    let count = Int(word(pack, 8))
    let trailer = Data(pack.suffix(20))
    #expect(Data(Insecure.SHA1.hash(data: Data(pack.dropLast(20)))) == trailer)
    #expect(index.starts(with: [0xFF, 0x74, 0x4F, 0x63]))
    #expect(word(index, 4) == 2)
    #expect(Data(Insecure.SHA1.hash(data: Data(index.dropLast(20)))) == Data(index.suffix(20)))
    let total = Int(word(index, 8 + 255 * 4))
    #expect(total == count)
    let names = 8 + 256 * 4
    let offsets = names + count * 20 + count * 4
    var located: [(id: Data, offset: Int)] = []
    for indexNumber in 0..<count {
        let name = Data(index[names + indexNumber * 20..<names + (indexNumber + 1) * 20])
        let offset = Int(word(index, offsets + indexNumber * 4))
        #expect(offset & 0x8000_0000 == 0)
        located.append((name, offset))
    }
    let ordered = located.sorted { $0.offset < $1.offset }
    var objects: [PackedObject] = []
    for (position, item) in ordered.enumerated() {
        let end = position + 1 < ordered.count ? ordered[position + 1].offset : pack.count - 20
        let slice = Array(pack[item.offset..<end])
        let header = objectHeader(slice)
        let payload = Array(slice.dropFirst(header.used))
        #expect(payload.first == 0x78)
        let raw = Data(payload.dropFirst(2).dropLast(4))
        var content = Data(count: header.size)
        let written = content.withUnsafeMutableBytes { dst -> Int in
            raw.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase.assumingMemoryBound(to: UInt8.self), header.size,
                    srcBase.assumingMemoryBound(to: UInt8.self), raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        #expect(written == header.size)
        let type = ["commit", "tree", "blob"][Int(header.type) - 1]
        var hashed = Data("\(type) \(content.count)\0".utf8)
        hashed.append(content)
        let id = Data(Insecure.SHA1.hash(data: hashed))
        #expect(id == item.id)
        objects.append(PackedObject(type: type, content: content, id: id))
    }
    return objects
}

private func objectHeader(_ bytes: [UInt8]) -> (type: UInt8, size: Int, used: Int) {
    var used = 0
    var byte = bytes[0]
    let type = (byte >> 4) & 0x07
    var size = Int(byte & 0x0F)
    var shift = 4
    used = 1
    while byte & 0x80 != 0 {
        byte = bytes[used]
        size |= Int(byte & 0x7F) << shift
        shift += 7
        used += 1
    }
    return (type, size, used)
}

private func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8
        | UInt32(bytes[offset + 3])
}
