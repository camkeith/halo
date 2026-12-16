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
