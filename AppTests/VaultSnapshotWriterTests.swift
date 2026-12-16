import Darwin
import Foundation
import Testing

@testable import Halo

@Suite struct VaultSnapshotWriterTests {
    @Test func aSnapshotWritesFilesAndOmitsHistory() throws {
        try fixture { base in
            let pick = try directory("Pick", in: base)
            let root = try VaultRoot(picked: pick, protecting: [])
            let stage = try root.makeStaging()
            try VaultSnapshotWriter.write(
                [("Work/Today.md", Data("See [[Plan]].\n".utf8))], history: nil, into: stage.root)
            let stageURL = pick.appending(path: stage.name)
            let text = try String(contentsOf: stageURL.appending(path: "Work/Today.md"), encoding: .utf8)
            #expect(text == "See [[Plan]].\n")
            #expect(!FileManager.default.fileExists(atPath: stageURL.appending(path: "History.git").path))
            let manifest = try Data(contentsOf: stageURL.appending(path: VaultGenerationManifest.fileName))
            let decoded = try VaultGenerationManifest.decode(manifest)
            #expect(decoded.entries.map(\.path) == ["Work/Today.md"])
        }
    }

    @Test func historyIsASeparateBareRepository() throws {
        try fixture { base in
            let pick = try directory("Pick", in: base)
            let root = try VaultRoot(picked: pick, protecting: [])
            let stage = try root.makeStaging()
            let when = Date(timeIntervalSince1970: 1_700_000_000)
            let snapshots = try VaultGitHistory.snapshots([
                VaultHistoryEntry(
                    changeSetID: "s1", createdAt: when, versionID: "v1", noteID: "a", path: "Work/Today.md",
                    body: Data("See [[Plan]].\n".utf8))
            ])
            let history = try VaultGitPack.repository(snapshots)
            try VaultSnapshotWriter.write(
                [("Work/Today.md", Data("See [[Plan]].\n".utf8))], history: history, into: stage.root)
            let git = pick.appending(path: stage.name).appending(path: "History.git")
            #expect(FileManager.default.fileExists(atPath: git.appending(path: "HEAD").path))
            #expect(
                FileManager.default.fileExists(
                    atPath: git.appending(path: "objects/pack/\(history.packFileName)").path))
        }
    }

    @Test func aSnapshotWritesAndVerifiesEveryChunk() throws {
        try fixture { base in
            let root = try VaultRoot(picked: base, protecting: [])
            let stage = try root.makeStaging()
            let bytes = Data((0..<131_073).map { UInt8(truncatingIfNeeded: $0 / 3) })
            let manifest = try VaultSnapshotWriter.write([("Large.md", bytes), ("Empty.md", Data())], into: stage.root)
            let output = base.appending(path: stage.name)
            #expect(try Data(contentsOf: output.appending(path: "Large.md")) == bytes)
            #expect(try Data(contentsOf: output.appending(path: "Empty.md")).isEmpty)
            #expect(try Data(contentsOf: output.appending(path: VaultGenerationManifest.fileName)) == manifest.encode())
        }
    }

    @Test func cancellationBeforeWritingLeavesTheStageEmpty() async throws {
        try await Task {
            try fixture { base in
                let root = try VaultRoot(picked: base, protecting: [])
                let stage = try root.makeStaging()
                withUnsafeCurrentTask { $0?.cancel() }
                #expect(throws: CancellationError.self) {
                    try VaultSnapshotWriter.write([("A.md", Data("A".utf8))], into: stage.root)
                }
                let stageURL = base.appending(path: stage.name)
                #expect(try FileManager.default.contentsOfDirectory(atPath: stageURL.path).isEmpty)
            }
        }.value
    }

    @Test func publishRenamesTheStageAndRefusesAnExistingName() throws {
        try fixture { base in
            let pick = try directory("Pick", in: base)
            let outside = base.appending(path: "Outside.txt")
            try Data("sentinel\n".utf8).write(to: outside)
            let root = try VaultRoot(picked: pick, protecting: [])
            let stage = try root.makeStaging()
            try VaultSnapshotWriter.write(
                [("Work/Today.md", Data("See [[Plan]].\n".utf8))], history: nil, into: stage.root)
            try root.publish(stage: stage, as: "Vault")
            let text = try String(contentsOf: pick.appending(path: "Vault/Work/Today.md"), encoding: .utf8)
            #expect(text == "See [[Plan]].\n")
            #expect(!FileManager.default.fileExists(atPath: pick.appending(path: stage.name).path))
            let again = try root.makeStaging()
            try VaultSnapshotWriter.write([("Work/Today.md", Data("other\n".utf8))], history: nil, into: again.root)
            #expect(throws: VaultPathError.invalidPath) { try root.publish(stage: again, as: "Vault") }
            #expect(
                try String(contentsOf: pick.appending(path: "Vault/Work/Today.md"), encoding: .utf8)
                    == "See [[Plan]].\n")
            #expect(FileManager.default.fileExists(atPath: pick.appending(path: again.name).path))
            #expect(try String(contentsOf: outside, encoding: .utf8) == "sentinel\n")
        }
    }

    @Test func publishRefusesAReplacementStagingDirectory() throws {
        try fixture { base in
            let root = try VaultRoot(picked: base, protecting: [])
            let stage = try root.makeStaging()
            let replacement = try root.makeStaging()
            for directory in [stage, replacement] {
                try VaultSnapshotWriter.write([("Today.md", Data("original\n".utf8))], into: directory.root)
            }
            let stagePath = base.appending(path: stage.name)
            try FileManager.default.moveItem(at: stagePath, to: base.appending(path: "Moved"))
            try FileManager.default.moveItem(at: base.appending(path: replacement.name), to: stagePath)

            #expect(throws: VaultPathError.unsupportedObject) { try root.publish(stage: stage, as: "Vault") }
            #expect(!FileManager.default.fileExists(atPath: base.appending(path: "Vault").path))
            #expect(FileManager.default.fileExists(atPath: stagePath.appending(path: "Today.md").path))
        }
    }

    @Test func aNoteCannotClaimTheHistoryDirectory() throws {
        try fixture { base in
            let pick = try directory("Pick", in: base)
            let root = try VaultRoot(picked: pick, protecting: [])
            let stage = try root.makeStaging()
            #expect(throws: VaultPathError.invalidPath) {
                try VaultSnapshotWriter.write(
                    [("History.git/HEAD", Data("no".utf8))], history: nil, into: stage.root)
            }
        }
    }

    private func fixture(_ run: (URL) throws -> Void) throws {
        let path = try #require(ProcessInfo.processInfo.environment["TMPDIR"])
        let resolved = try #require(realpath(path, nil))
        defer { free(resolved) }
        let temporary = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
        let base = try directory(UUID().uuidString, in: temporary)
        defer { try? FileManager.default.removeItem(at: base) }
        try run(base)
    }

    private func directory(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}
