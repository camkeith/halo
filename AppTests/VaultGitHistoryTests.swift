import Foundation
import Testing

@testable import Halo

@Suite struct VaultGitHistoryTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func oneChangeSetIsOneSnapshotAtTheCurrentPath() throws {
        let entries = [
            entry("s1", at: 0, version: "v1", note: "a", path: "Old/A.md", body: "one\n"),
            entry("s1", at: 0, version: "v2", note: "b", path: "Notes/B.md", body: "two\n"),
            entry("s2", at: 60, version: "v3", note: "a", path: "Notes/A.md", body: "three\n"),
        ]
        let snapshots = try VaultGitHistory.snapshots(entries)
        #expect(snapshots.count == 2)
        #expect(snapshots[0].files.map(\.path).sorted() == ["Notes/A.md", "Notes/B.md"])
        #expect(body("Notes/A.md", in: snapshots[0]) == "one\n")
        #expect(body("Notes/B.md", in: snapshots[0]) == "two\n")
        #expect(body("Notes/A.md", in: snapshots[1]) == "three\n")
        #expect(body("Notes/B.md", in: snapshots[1]) == "two\n")
        #expect(snapshots[0].files.contains { $0.path == "Old/A.md" } == false)
    }

    @Test func aMissingVersionNeverAppears() throws {
        let entries = [
            entry("s1", at: 0, version: "v1", note: "a", path: "Notes/A.md", body: "kept\n"),
            entry("s3", at: 120, version: "v3", note: "a", path: "Notes/A.md", body: "later\n"),
        ]
        let snapshots = try VaultGitHistory.snapshots(entries)
        let texts = snapshots.flatMap(\.files).map { String(decoding: $0.bytes, as: UTF8.self) }
        #expect(texts == ["kept\n", "later\n"])
        #expect(!texts.contains("secret\n"))
    }

    @Test func emptyHistoryAndUnsafePathsAreRefused() {
        #expect(throws: VaultGitPackError.emptyHistory) { try VaultGitHistory.snapshots([]) }
        #expect(throws: VaultPathError.invalidPath) {
            try VaultGitHistory.snapshots([
                entry("s1", at: 0, version: "v1", note: "a", path: "../A.md", body: "x")
            ])
        }
        #expect(throws: VaultGitPackError.duplicatePath) {
            try VaultGitHistory.snapshots([
                entry("s1", at: 0, version: "v1", note: "a", path: "Notes/A.md", body: "x"),
                entry("s1", at: 0, version: "v2", note: "b", path: "Notes/A.md", body: "y"),
            ])
        }
    }

    private func entry(
        _ changeSet: String, at offset: TimeInterval, version: String, note: String, path: String, body: String
    ) -> VaultHistoryEntry {
        VaultHistoryEntry(
            changeSetID: changeSet, createdAt: start.addingTimeInterval(offset), versionID: version,
            noteID: note, path: path, body: Data(body.utf8))
    }

    private func body(_ path: String, in snapshot: VaultGitSnapshot) -> String {
        let bytes = snapshot.files.first { $0.path == path }?.bytes ?? Data()
        return String(decoding: bytes, as: UTF8.self)
    }
}
