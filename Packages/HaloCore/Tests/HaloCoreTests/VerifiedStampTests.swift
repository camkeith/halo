import CryptoKit
import Foundation
import HaloCore
import Testing

@Suite struct VerifiedStampTests {
    private static let contents: [String: Data] = [
        "weights.bin": Data((0..<8192).map { UInt8($0 % 251) }),
        "sub/config.json": Data(#"{"halo":true}"#.utf8),
    ]

    private static let spec = ModelSpec(
        id: "stamp-test",
        repo: "halo-test/stamped",
        revision: String(repeating: "1", count: 40),
        files: contents.keys.sorted().map { path in
            let data = contents[path]!
            let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return ModelFile(path: path, size: Int64(data.count), sha256: hex)
        },
        license: "test",
        attribution: "test"
    )

    /// Installs the files under a fresh temporary root, runs `body` with the install directory, then removes the root.
    private func withInstall(_ body: (URL, URL) throws -> Void) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "halo-stamp-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let directory = ModelStoreLocation.installDirectory(for: Self.spec, root: root)
        for (path, data) in Self.contents {
            let url = directory.appending(path: path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try body(root, directory)
    }

    private func modificationTime(of url: URL) -> timespec {
        var info = stat()
        #expect(lstat(url.path, &info) == 0)
        return info.st_mtimespec
    }

    private func setModificationTime(of url: URL, to time: timespec) {
        var times = [time, time]
        #expect(utimensat(AT_FDCWD, url.path, &times, 0) == 0)
    }

    @Test func captureThenMatch() throws {
        try withInstall { root, directory in
            let stamp = try VerifiedStamp.capture(spec: Self.spec, directory: directory)
            #expect(stamp.matches(spec: Self.spec, directory: directory))
            let url = ModelStoreLocation.stampFile(for: Self.spec, root: root)
            try stamp.write(to: url)
            let read = try #require(VerifiedStamp.read(from: url))
            #expect(read.files == stamp.files)
            #expect(read.matches(spec: Self.spec, directory: directory))
        }
    }

    @Test func touchedModificationTimeFailsToMatch() throws {
        try withInstall { _, directory in
            let stamp = try VerifiedStamp.capture(spec: Self.spec, directory: directory)
            let url = directory.appending(path: "weights.bin")
            var time = modificationTime(of: url)
            time.tv_sec -= 10
            setModificationTime(of: url, to: time)
            #expect(!stamp.matches(spec: Self.spec, directory: directory))
        }
    }

    @Test func changedSizeFailsToMatch() throws {
        try withInstall { _, directory in
            let stamp = try VerifiedStamp.capture(spec: Self.spec, directory: directory)
            let url = directory.appending(path: "sub/config.json")
            let original = modificationTime(of: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data([0x0a]))
            try handle.close()
            setModificationTime(of: url, to: original)
            #expect(!stamp.matches(spec: Self.spec, directory: directory))
        }
    }

    @Test func replacedInodeFailsToMatch() throws {
        try withInstall { _, directory in
            let stamp = try VerifiedStamp.capture(spec: Self.spec, directory: directory)
            let url = directory.appending(path: "weights.bin")
            let original = modificationTime(of: url)
            let replacement = directory.appending(path: "weights.bin.new")
            try Self.contents["weights.bin"]!.write(to: replacement)
            #expect(rename(replacement.path, url.path) == 0)
            setModificationTime(of: url, to: original)
            #expect(!stamp.matches(spec: Self.spec, directory: directory))
        }
    }

    @Test func missingFileOrForeignManifestFailsToMatch() throws {
        try withInstall { _, directory in
            let stamp = try VerifiedStamp.capture(spec: Self.spec, directory: directory)
            let other = ModelSpec(
                id: "other", repo: Self.spec.repo, revision: Self.spec.revision,
                files: Array(Self.spec.files.prefix(1)), license: "test", attribution: "test")
            #expect(!stamp.matches(spec: other, directory: directory))
            try FileManager.default.removeItem(at: directory.appending(path: "weights.bin"))
            #expect(!stamp.matches(spec: Self.spec, directory: directory))
        }
    }

    @Test func stampFileIsOutsideTheInstallDirectory() {
        let root = URL(filePath: "/tmp/halo-root", directoryHint: .isDirectory)
        let stamp = ModelStoreLocation.stampFile(for: Self.spec, root: root)
        let install = ModelStoreLocation.installDirectory(for: Self.spec, root: root)
        #expect(stamp.path == "/tmp/halo-root/.stamps/halo-test/stamped@\(Self.spec.revision).json")
        #expect(!stamp.path.hasPrefix(install.path + "/"))
        #expect(!stamp.path.hasPrefix(ModelStoreLocation.stagingDirectory(for: Self.spec, root: root).path + "/"))
    }
}
