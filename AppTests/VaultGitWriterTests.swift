import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import Halo

@Suite struct VaultGitWriterTests {
    private let when = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func replayThenReconcileMatchesSnapshotOracle() async throws {
        try await fixture { root, url in
            let writer = try VaultGitWriter(staging: root, waitForWork: {})
            let retained = VaultGitFile(path: "Old/Only.pdf", bytes: Data([1, 2, 3]))
            let first = VaultGitFile(path: "Notes/A.md", bytes: Data(repeating: 65, count: 10_000))
            let stable = VaultGitFile(path: "Other/B.md", bytes: Data())
            var changed = first
            changed.bytes.replaceSubrange(100..<400, with: Data(repeating: 66, count: 200))
            try await writer.commit(
                changes: [retained, first, stable].map { .put(path: $0.path, bytes: $0.bytes) }, at: when)
            try await writer.commit(
                changes: [.remove(path: retained.path), .put(path: changed.path, bytes: changed.bytes)], at: when)
            for file in [first, stable] {
                try root.makeDirectory(String(file.path.split(separator: "/")[0]))
                try root.withNewFile(file.path) { fd in
                    try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: file.bytes)
                }
            }
            let paths = [first.path, stable.path]
            try await writer.reconcileCurrent(paths: paths, at: when)
            try await writer.reconcileCurrent(paths: paths, at: when)
            let head = try await writer.finish()
            let expected = try VaultGitPack.repository([
                .init(files: [first, retained, stable], committedAt: when),
                .init(files: [changed, stable], committedAt: when),
                .init(files: [first, stable], committedAt: when),
            ])
            #expect(head == expected.commit)
            let git = url.appending(path: "History.git")
            #expect(try Data(contentsOf: git.appending(path: "refs/heads/main")) == expected.branch)
            let directory = git.appending(path: "objects/pack")
            let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(entries.count == 2)
            let name = try #require(entries.first { $0.hasSuffix(".pack") })
            let pack = try Data(contentsOf: directory.appending(path: name))
            let idx = try Data(
                contentsOf: directory.appending(path: name.replacingOccurrences(of: ".pack", with: ".idx")))
            #expect(Data(Insecure.SHA1.hash(data: pack.dropLast(20))) == pack.suffix(20))
            #expect(Data(Insecure.SHA1.hash(data: idx.dropLast(20))) == idx.suffix(20))
            #expect(idx.dropLast(20).suffix(20) == pack.suffix(20))
            #expect(idx.prefix(1032 + Int(pack[11]) * 20) == expected.index.prefix(1032 + Int(pack[11]) * 20))
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() == [
                    "History.git", "Notes", "Other",
                ])
        }
    }

    @Test func emptyCurrentTreeAndGuardCancellation() async throws {
        try await fixture { root, _ in
            let counter = Checkpoints()
            let interrupted = try VaultGitWriter(staging: root) { try await counter.check() }
            await #expect(throws: CancellationError.self) {
                try await interrupted.commit(
                    changes: [.put(path: "A.md", bytes: Data(repeating: 1, count: 1_000_000))], at: when)
            }
            #expect(try await root.scan().files.isEmpty)
            let writer = try VaultGitWriter(staging: root, waitForWork: {})
            try await writer.reconcileCurrent(paths: [], at: when)
            let head = try await writer.finish()
            #expect(head == (try VaultGitPack.repository([.init(files: [], committedAt: when)])).commit)
        }
    }

    @Test(arguments: [1, 2, 3])
    func cancellationWhilePackUnitIsDenied(_ deniedAt: Int) async throws {
        try await fixture { root, _ in
            let attempts = Mutex(0)
            let writer = try VaultGitWriter(
                staging: root,
                admitPackWork: {
                    attempts.withLock { count in
                        count += 1
                        return count == deniedAt ? nil : .now
                    }
                },
                waitForWork: {
                    if attempts.withLock({ $0 }) >= deniedAt { throw CancellationError() }
                })
            // A small first blob submits its header, one deflate unit, and one compressed append.
            await #expect(throws: CancellationError.self) {
                try await writer.commit(changes: [.put(path: "A.md", bytes: Data([1, 2, 3]))], at: when)
            }
            #expect(attempts.withLock { $0 } == deniedAt)
            #expect(try await root.scan().files.isEmpty)
        }
    }

    @Test func compressedAppendResumesWithIdenticalPackAndIndex() async throws {
        try await fixture { root, url in
            let attempts = Mutex(0)
            let reopened = Mutex(false)
            let writer = try VaultGitWriter(
                staging: root,
                admitPackWork: {
                    attempts.withLock { count in
                        count += 1
                        return count == 3 ? nil : .now
                    }
                },
                waitForWork: {
                    if attempts.withLock({ $0 }) == 3 { reopened.withLock { $0 = true } }
                })
            let changes: [VaultGitWriter.Change] = [.put(path: "A.md", bytes: Data(repeating: 65, count: 512))]
            try await writer.commit(changes: changes, at: when)
            let head = try await writer.finish()
            #expect(reopened.withLock { $0 })

            try await fixture { baselineRoot, baselineURL in
                let baseline = try VaultGitWriter(staging: baselineRoot, waitForWork: {})
                try await baseline.commit(changes: changes, at: when)
                #expect(try await baseline.finish() == head)
                let path = "History.git/objects/pack"
                let baselinePack = baselineURL.appending(path: path)
                let resumedPack = url.appending(path: path)
                let files = try FileManager.default.contentsOfDirectory(atPath: baselinePack.path).sorted()
                #expect(files.count == 2)
                #expect(try FileManager.default.contentsOfDirectory(atPath: resumedPack.path).sorted() == files)
                for name in files {
                    let bytes = try Data(contentsOf: baselinePack.appending(path: name))
                    #expect(try Data(contentsOf: resumedPack.appending(path: name)) == bytes)
                }
            }
        }
    }

    @Test func refusesUnsafeAndCollidingChanges() async throws {
        try await fixture { root, _ in
            for name in ["../X", "History.git/HEAD", "halo-manifest", ".git/config"] {
                let writer = try VaultGitWriter(staging: root, waitForWork: {})
                await #expect(throws: VaultPathError.invalidPath) {
                    try await writer.commit(changes: [.put(path: name, bytes: Data())], at: when)
                }
            }
            for name in ["A.md", "a.md", "A.md/file"] {
                let writer = try VaultGitWriter(staging: root, waitForWork: {})
                await #expect(throws: VaultGitPackError.duplicatePath) {
                    try await writer.commit(
                        changes: [.put(path: "A.md", bytes: Data()), .put(path: name, bytes: Data())], at: when)
                }
            }
        }
    }

    private actor Checkpoints {
        var count = 0
        func check() throws {
            count += 1
            if count == 12 { throw CancellationError() }
        }
    }

    private func fixture(_ body: (VaultRoot, URL) async throws -> Void) async throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(resolved) }
        let url = URL(filePath: String(cString: resolved), directoryHint: .isDirectory).appending(
            path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let stage = try VaultRoot(picked: url, protecting: []).makeStaging()
        try await body(stage.root, url.appending(path: stage.name))
    }
}
