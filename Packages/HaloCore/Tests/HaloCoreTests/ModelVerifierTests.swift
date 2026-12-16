import CryptoKit
import Foundation
import HaloCore
import Testing

@Suite struct ModelVerifierTests {
    private static let contents: [String: Data] = [
        "a.bin": Data((0..<4096).map { UInt8($0 % 251) }),
        "sub/b.json": Data(#"{"halo":true}"#.utf8),
    ]

    private static let spec = ModelSpec(
        id: "test-model",
        repo: "halo-test/model",
        revision: String(repeating: "0", count: 40),
        files: contents.keys.sorted().map { path in
            let data = contents[path]!
            let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return ModelFile(path: path, size: Int64(data.count), sha256: hex)
        },
        license: "test",
        attribution: "test"
    )

    /// Writes every file of `spec` into a fresh temporary directory, runs `body`, then removes the directory.
    private func withInstalledFiles(_ body: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appending(path: "halo-verifier-\(UUID().uuidString)")
        defer {
            try? manager.removeItem(at: directory)
            #expect(!manager.fileExists(atPath: directory.path))
        }
        for (path, data) in Self.contents {
            let url = directory.appending(path: path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try body(directory)
    }

    private func expectFailure(_ expected: ModelIntegrityError, in directory: URL) {
        #expect(throws: expected) { try ModelVerifier.verify(Self.spec, in: directory) }
    }

    @Test func allFilesGoodPasses() throws {
        try withInstalledFiles { directory in
            #expect(throws: Never.self) { try ModelVerifier.verify(Self.spec, in: directory) }
        }
    }

    @Test func missingFileThrowsMissingFile() throws {
        try withInstalledFiles { directory in
            try FileManager.default.removeItem(at: directory.appending(path: "sub/b.json"))
            expectFailure(.missingFile(path: "sub/b.json"), in: directory)
        }
    }

    @Test func symbolicLinkToACorrectFileThrowsNotRegularFile() throws {
        try withInstalledFiles { directory in
            let manager = FileManager.default
            let link = directory.appending(path: "a.bin")
            let target = directory.appending(path: "real-a.bin")
            try manager.moveItem(at: link, to: target)
            try manager.createSymbolicLink(at: link, withDestinationURL: target)
            expectFailure(.notRegularFile(path: "a.bin"), in: directory)
        }
    }

    @Test func symbolicLinkFolderThrowsNotRegularFile() throws {
        try withInstalledFiles { directory in
            let manager = FileManager.default
            let link = directory.appending(path: "sub")
            let target = directory.appending(path: "real-sub")
            try manager.moveItem(at: link, to: target)
            try manager.createSymbolicLink(at: link, withDestinationURL: target)
            expectFailure(.notRegularFile(path: "sub/b.json"), in: directory)
        }
    }

    @Test func unsearchableFolderThrowsUnreadable() throws {
        try withInstalledFiles { directory in
            let manager = FileManager.default
            let url = directory.appending(path: "sub")
            try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            expectFailure(.unreadable(path: "sub/b.json"), in: directory)
        }
    }

    @Test func unreadableFileThrowsUnreadable() throws {
        try withInstalledFiles { directory in
            let manager = FileManager.default
            let url = directory.appending(path: "a.bin")
            try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
            expectFailure(.unreadable(path: "a.bin"), in: directory)
        }
    }

    @Test func shortFileThrowsSizeMismatch() throws {
        try withInstalledFiles { directory in
            try Data(Self.contents["a.bin"]!.prefix(100)).write(to: directory.appending(path: "a.bin"))
            expectFailure(.sizeMismatch(path: "a.bin", expected: 4096, actual: 100), in: directory)
        }
    }

    @Test func flippedByteThrowsChecksumMismatch() throws {
        try withInstalledFiles { directory in
            var data = Self.contents["a.bin"]!
            data[1000] ^= 0xFF
            try data.write(to: directory.appending(path: "a.bin"))
            expectFailure(.checksumMismatch(path: "a.bin"), in: directory)
        }
    }

    @Test func extraUnlistedFileIsIgnored() throws {
        try withInstalledFiles { directory in
            try Data("extra".utf8).write(to: directory.appending(path: "README.md"))
            #expect(throws: Never.self) { try ModelVerifier.verify(Self.spec, in: directory) }
        }
    }
}
