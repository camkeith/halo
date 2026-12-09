import CryptoKit
import Darwin
import Foundation
import HaloCore
import Testing
import os

@testable import HaloData

@Suite struct AttachmentFileTests {
    @Test(arguments: [0, 1, AttachmentFile.defaultFrameBytes * 2 + 17])
    func roundTrip(count: Int) throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let key = SymmetricKey(size: .bits256)
        let url = directory.appending(path: "a.haloatt")
        let written = try AttachmentFile.write(from: .data(plain), to: url, fileID: UUID(), fileKey: key)
        #expect(written.count == count)
        #expect(written.hash == AskDraftAttachment(data: plain, kind: "other").hash)
        #expect(try AttachmentFile.read(from: url, fileKey: key) == plain)
        #expect(mode(of: url) == 0o600)
    }

    @Test func threeFramesFromAFileRoundTrip() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = Data((0..<(AttachmentFile.defaultFrameBytes * 3)).map { UInt8(truncatingIfNeeded: $0) })
        let source = directory.appending(path: "source.bin")
        try plain.write(to: source)
        let key = SymmetricKey(size: .bits256)
        let url = directory.appending(path: "b.haloatt")
        try AttachmentFile.write(from: .file(source), to: url, fileID: UUID(), fileKey: key)
        let frames = 3
        #expect(fileSize(url) == AttachmentFile.headerLength + plain.count + frames * (9 + 16))
        #expect(try AttachmentFile.read(from: url, fileKey: key) == plain)
    }

    @Test func oversizedSourceIsRefusedBeforeCreatingAnEncryptedFile() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.bin")
        try Data().write(to: source)
        let input = try FileHandle(forWritingTo: source)
        try input.truncate(atOffset: UInt64(AskAttachmentLimits.maxFileBytes) + 1)
        try input.close()
        let destination = directory.appending(path: "out.haloatt")

        #expect(throws: StoreError.invalidAttachment) {
            try AttachmentFile.write(
                from: .file(source), to: destination, fileID: UUID(), fileKey: SymmetricKey(size: .bits256))
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func aFlippedByteATruncationOrAnotherKeyFailsToOpen() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = Data(repeating: 7, count: AttachmentFile.defaultFrameBytes + 100)
        let key = SymmetricKey(size: .bits256)
        let url = directory.appending(path: "c.haloatt")
        try AttachmentFile.write(from: .data(plain), to: url, fileID: UUID(), fileKey: key)
        #expect(throws: StoreError.invalidAttachment) {
            try AttachmentFile.read(from: url, fileKey: SymmetricKey(size: .bits256))
        }
        let copy = directory.appending(path: "d.haloatt")
        try FileManager.default.copyItem(at: url, to: copy)
        try flipByte(copy, at: AttachmentFile.headerLength + 40)
        #expect(throws: StoreError.invalidAttachment) { try AttachmentFile.read(from: copy, fileKey: key) }
        // Cutting the file after its first full frame leaves no final frame.
        let cut = directory.appending(path: "e.haloatt")
        try FileManager.default.copyItem(at: url, to: cut)
        try truncateFile(cut, to: AttachmentFile.headerLength + 9 + AttachmentFile.defaultFrameBytes + 16)
        #expect(throws: StoreError.invalidAttachment) { try AttachmentFile.read(from: cut, fileKey: key) }
    }

    @Test func refusesOversizedFrameMetadataEvenWhenTheCiphertextAuthenticates() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = Data([1, 2, 3])
        let key = SymmetricKey(size: .bits256)
        let url = directory.appending(path: "frame.haloatt")
        try AttachmentFile.write(from: .data(plain), to: url, fileID: UUID(), fileKey: key)
        #expect(try AttachmentFile.read(from: url, fileKey: key) == plain)

        var encrypted = try Data(contentsOf: url)
        // Change only the advertised maximum, leaving the small authenticated payload intact.
        encrypted.replaceSubrange(32..<36, with: [0xff, 0xff, 0xff, 0xff])
        try encrypted.write(to: url)
        #expect(throws: StoreError.invalidAttachment) { try AttachmentFile.read(from: url, fileKey: key) }
    }

    @Test(arguments: [-1, 1])
    func blobReadRefusesAnAuthenticatedFileWithTheWrongStoredSize(delta: Int) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let plain = Data([1, 2, 3])
        let draft = AskDraftAttachment(data: plain, kind: "other")
        let neighbor = AskDraftAttachment(data: Data([4, 5]), kind: "other")
        let when = Date(timeIntervalSince1970: 1_796_000_000)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "compare", sentAt: when,
            lookIn: AskScope(shipped: [.dictations]),
            attachments: [
                AskAttachmentRef(blobHash: draft.hash, name: "first.bin"),
                AskAttachmentRef(blobHash: neighbor.hash, name: "second.bin"),
            ])
        try await store.createConversation(firstVersion: version, attachments: [draft, neighbor], at: when)
        #expect(try await store.blobData(hash: draft.hash) == plain)

        try await store.write { db in
            try db.execute(
                sql: "UPDATE ask_blob SET byte_count = ? WHERE hash = ?", arguments: [plain.count + delta, draft.hash])
        }
        await #expect(throws: StoreError.invalidAttachment) { try await store.blobData(hash: draft.hash) }
        #expect(try await store.blobData(hash: neighbor.hash) == Data([4, 5]))
    }

    @Test func theStoredFileIsNamedByARandomIDNeverTheHash() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let draft = AskDraftAttachment(data: Data("quarterly plan".utf8), kind: "text")
        let when = Date(timeIntervalSince1970: 1_796_000_000)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "summarize", sentAt: when,
            lookIn: AskScope(shipped: [.dictations]),
            attachments: [AskAttachmentRef(blobHash: draft.hash, name: "plan.txt")])
        try await store.createConversation(firstVersion: version, attachments: [draft], at: when)
        let files = try FileManager.default.contentsOfDirectory(
            atPath: fixture.root.appending(path: "Attachments").path)
        #expect(files.count == 1)
        let name = try #require(files.first)
        #expect(!name.contains(draft.hash))
        #expect(!name.contains(String(draft.hash.prefix(12))))
        #expect(name.hasSuffix(".haloatt"))
        let contents = try Data(contentsOf: fixture.root.appending(path: "Attachments/\(name)"))
        #expect(contents.range(of: Data("quarterly plan".utf8)) == nil)
        #expect(try await store.blobData(hash: draft.hash) == Data("quarterly plan".utf8))
        let attachments = fixture.root.appending(path: "Attachments")
        #expect(mode(of: attachments) == 0o700)
        let excluded = try attachments.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded != true)
    }

    @Test func aFiftyMegabyteFileWritesWithoutTwoCopiesInMemory() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = 50_000_000
        let source = directory.appending(path: "sparse.bin")
        #expect(FileManager.default.createFile(atPath: source.path, contents: nil))
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
        let sampler = ResidentSampler()
        sampler.start()
        let written = try AttachmentFile.write(
            from: .file(source), to: directory.appending(path: "f.haloatt"), fileID: UUID(),
            fileKey: SymmetricKey(size: .bits256))
        let peak = sampler.stop()
        #expect(written.count == size)
        #expect(peak < 2 * size, "peak resident growth \(peak) bytes")
        let draft = try AskDraftAttachment(fileURL: source, kind: "other")
        #expect(draft.byteCount == size)
    }
}

/// Samples this process's resident size every millisecond on its own thread and reports the largest growth over the
/// size when sampling started.
private final class ResidentSampler: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (running: false, baseline: 0, peak: 0))
    private var thread: Thread?

    func start() {
        let baseline = Self.resident()
        state.withLock { $0 = (true, baseline, baseline) }
        let thread = Thread { [state] in
            while state.withLock({ $0.running }) {
                let now = Self.resident()
                state.withLock { $0.peak = max($0.peak, now) }
                usleep(1_000)
            }
        }
        self.thread = thread
        thread.start()
    }

    func stop() -> Int {
        let now = Self.resident()
        return state.withLock { value in
            value.running = false
            value.peak = max(value.peak, now)
            return value.peak - value.baseline
        }
    }

    static func resident() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) : 0
    }
}

private func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
        path: "halo-attachment-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
