import Foundation
import Testing

/// The regular files directly in the temporary folder. Every app on the Mac writes there.
struct TemporaryFiles {
    /// A file as it is now: written again, it is another one.
    private struct File: Hashable {
        let name: String
        let size: Int
        let modified: Date
        let number: UInt64
    }
    private let files: Set<File>
    var names: Set<String> { Set(files.map(\.name)) }

    init() throws {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .fileIdentifierKey,
        ]
        // The folder can hold thousands of entries; asked for up front, their facts are read together.
        let entries = try FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: Array(keys))
        files = Set(
            entries.compactMap { url in
                // Another app's file can be gone by now.
                guard !url.lastPathComponent.hasPrefix("halo-slot."),
                    let facts = try? url.resourceValues(forKeys: keys), facts.isRegularFile == true
                else { return nil }
                return File(
                    name: url.lastPathComponent, size: facts.fileSize ?? 0,
                    modified: facts.contentModificationDate ?? .distantPast, number: facts.fileIdentifier ?? 0)
            })
    }

    /// The names of the files written since. One that holds any of `secrets` fails the test here, whatever a later
    /// round finds.
    func written(holding secrets: [Data], sourceLocation: SourceLocation = #_sourceLocation) throws -> Set<String> {
        let new = try TemporaryFiles().files.subtracting(files)
        // Read, not mapped: another app can shorten its file meanwhile. No fixture is near this size.
        for name in new.filter({ $0.size < 50_000_000 }).map(\.name) {
            let file = FileManager.default.temporaryDirectory.appending(path: name)
            guard let bytes = try? Data(contentsOf: file) else { continue }
            if secrets.contains(where: { !$0.isEmpty && bytes.range(of: $0) != nil }) {
                Issue.record("The temporary file \(name) holds the user's data", sourceLocation: sourceLocation)
            }
        }
        return Set(new.map(\.name))
    }
}

/// `round` does the whole thing and returns the temporary files written since it began. What Halo writes is there every
/// time; a file of another app is not there three times in a row (#247). A file that was there before the first round,
/// such as a log that another app adds to, counts only when it holds the user's data.
@MainActor func expectNoTemporaryFile(
    sourceLocation: SourceLocation = #_sourceLocation, _ round: () async throws -> Set<String>
) async throws {
    let already = try TemporaryFiles().names
    var rounds: [[String]] = []
    for _ in 0..<3 {
        let new = try await round().subtracting(already)
        if new.isEmpty { return }
        rounds.append(new.sorted())
    }
    Issue.record(
        "Each of three rounds left a new temporary file: \(rounds)", sourceLocation: sourceLocation)
}

/// A stretch of `samples` as a sound file could hold it: 32-bit floats or 16-bit integers.
func storedForms(of samples: [Float]) -> [Data] {
    let part = samples.dropFirst(samples.count / 2).prefix(64)
    return [
        part.withUnsafeBytes { Data($0) },
        part.map { Int16(max(-1, min(1, $0)) * 32_767) }.withUnsafeBytes { Data($0) },
    ]
}

@Suite(.serialized) @MainActor struct TemporaryFileCheckTests {
    private func file(_ name: String) -> URL { FileManager.default.temporaryDirectory.appending(path: name) }

    /// Under a new name each time, or the same one, which the second round finds there already.
    @Test(arguments: [false, true]) func aFileWrittenEachTimeIsFound(sameName: Bool) async throws {
        let id = UUID().uuidString
        var rounds = 0
        defer { for n in 0...3 { try? FileManager.default.removeItem(at: file("halo-check-\(id)-\(n)")) } }
        await withKnownIssue {
            try await expectNoTemporaryFile {
                let before = try TemporaryFiles()
                rounds += 1
                try Data("words".utf8).write(to: file("halo-check-\(id)-\(sameName ? 0 : rounds)"))
                return try before.written(holding: [])
            }
        }
        #expect(rounds == 3)
    }

    /// A leak that happens once, as when the file is there already, has no second round to show itself in.
    @Test func aFileWithTheUsersDataFailsAtOnce() throws {
        let name = "halo-check-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: file(name)) }
        let samples = (0..<1_000).map { sin(Float($0) / 7) }
        let before = try TemporaryFiles()
        try (Data("header".utf8) + samples.withUnsafeBytes { Data($0) }).write(to: file(name))
        withKnownIssue { _ = try before.written(holding: storedForms(of: samples)) }
        #expect(try before.written(holding: [Data("another secret".utf8)]).contains(name))
    }

    @Test func aFileThatAnotherAppAddsToIsForgiven() async throws {
        let log = file("halo-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: log) }
        try Data("line".utf8).write(to: log)
        var rounds = 0
        try await expectNoTemporaryFile {
            let before = try TemporaryFiles()
            rounds += 1
            try Data(repeating: 1, count: 10 * rounds).write(to: log)
            return try before.written(holding: []).intersection([log.lastPathComponent])
        }
        #expect(rounds == 1)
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
