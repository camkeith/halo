import Foundation
import Testing

/// Regular files directly in the temporary folder, by name. Every app on the Mac writes there, so a file can also go
/// between the listing and the question what it is.
func temporaryFileNames() throws -> Set<String> {
    let files = FileManager.default
    let entries = try files.contentsOfDirectory(
        at: files.temporaryDirectory, includingPropertiesForKeys: [.isRegularFileKey])
    return Set(
        entries.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map(\.lastPathComponent).filter { !$0.hasPrefix("halo-slot.") })
}

/// `round` does the whole thing and returns the temporary files that are new since it began. What Halo writes is there
/// every time; a file of another app is not there three times in a row (#247).
@MainActor func expectNoTemporaryFile(
    sourceLocation: SourceLocation = #_sourceLocation, _ round: () async throws -> Set<String>
) async throws {
    var new: Set<String> = []
    for _ in 0..<3 {
        new = try await round()
        if new.isEmpty { return }
    }
    Issue.record(
        "Each of three rounds left a new temporary file, the last \(new.sorted())", sourceLocation: sourceLocation)
}

@MainActor struct TemporaryFileCheckTests {
    private func write() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "halo-check-\(UUID().uuidString)")
        try Data("words".utf8).write(to: file)
        return file
    }

    @Test func aFileWrittenEachTimeIsFound() async throws {
        var files: [URL] = []
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        await withKnownIssue {
            try await expectNoTemporaryFile {
                let before = try temporaryFileNames()
                files.append(try write())
                return try temporaryFileNames().subtracting(before)
            }
        }
        #expect(files.count == 3)
    }

    @Test func anotherAppsFileIsForgiven() async throws {
        var rounds = 0
        try await expectNoTemporaryFile {
            rounds += 1
            return rounds < 3 ? ["other.tmp"] : []
        }
        #expect(rounds == 3)
    }
}
