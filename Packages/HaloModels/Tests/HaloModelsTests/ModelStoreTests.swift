import CryptoKit
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloModels

/// `ModelStore` against `FakeModelFileSource`, each test in its own temporary root.
@Suite struct ModelStoreTests {
    private static let contents: [(path: String, data: Data)] = [
        ("a.bin", 100), ("sub/b.bin", 2048), ("sub/deeper/c.bin", 4096), ("d.json", 10), ("e.txt", 777),
    ].enumerated().map { index, entry in
        (entry.0, Data((0..<entry.1).map { UInt8(truncatingIfNeeded: $0 &* (index + 3) &+ index) }))
    }

    private static let spec = ModelSpec(
        id: "test-model",
        repo: "halo-test/model",
        revision: "0123456789abcdef0123456789abcdef01234567",
        files: contents.map { path, data in
            ModelFile(
                path: path, size: Int64(data.count),
                sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        },
        license: "test",
        attribution: "test"
    )

    private static var paths: [String] { spec.files.map(\.path) }

    /// A temporary root, the fake source and a store with unlimited space. The root is removed afterwards.
    private final class Fixture: Sendable {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-store-\(UUID().uuidString)")
        let source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: ModelStoreTests.contents))
        var store: ModelStore {
            ModelStore(
                root: root, source: source, egress: ModelEgressPolicy(isOffline: false),
                availableCapacity: { _ in .max })
        }
        var installDirectory: URL { ModelStoreLocation.installDirectory(for: ModelStoreTests.spec, root: root) }
        var staging: URL { ModelStoreLocation.stagingDirectory(for: ModelStoreTests.spec, root: root) }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        func stagedFileVerifies(_ index: Int) -> Bool {
            let file = ModelStoreTests.spec.files[index]
            return (try? ModelVerifier.verifyFile(file, at: staging.appending(path: file.path))) != nil
        }

        /// Writes the correct bytes of the files at `indices` into staging.
        func stage(_ indices: [Int]) throws {
            for index in indices {
                let (path, data) = ModelStoreTests.contents[index]
                let url = staging.appending(path: path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
        }

        func install(_ progress: ProgressLog = ProgressLog()) async throws -> URL {
            try await store.install(ModelStoreTests.spec) { progress.append($0, $1) }
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    final class ProgressLog: Sendable {
        private let values = Mutex<[[Int64]]>([])
        func append(_ completed: Int64, _ total: Int64) { values.withLock { $0.append([completed, total]) } }
        var last: [Int64]? { values.withLock { $0.last } }
    }

    // MARK: - install

    @Test func freshInstallRequestsExactlyTheManifestAtThePinnedRevision() async throws {
        let fixture = Fixture()
        let locks = ModelStoreLocation.hubCacheDirectory(root: fixture.root).appending(path: ".locks")
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        let progress = ProgressLog()
        let directory = try await fixture.install(progress)

        #expect(directory == fixture.installDirectory)
        #expect(fixture.source.requestedPaths == Self.paths)
        #expect(fixture.source.requests.allSatisfy { $0.repo == Self.spec.repo && $0.revision == Self.spec.revision })
        #expect(throws: Never.self) { try ModelVerifier.verify(Self.spec, in: directory) }
        for path in Self.paths { #expect(fixture.exists(directory.appending(path: path))) }
        #expect(!fixture.exists(fixture.staging))
        #expect(!fixture.exists(fixture.root.appending(path: ".staging")))
        #expect(!fixture.exists(ModelStoreLocation.hubCacheDirectory(root: fixture.root)))
        #expect(fixture.source.discardedRepos == [Self.spec.repo])
        #expect(progress.last == [Self.spec.totalBytes, Self.spec.totalBytes])
    }

    @Test func secondInstallMakesNoRequest() async throws {
        let fixture = Fixture()
        _ = try await fixture.install()
        let firstCount = fixture.source.requests.count
        let directory = try await fixture.install()
        #expect(directory == fixture.installDirectory)
        #expect(fixture.source.requests.count == firstCount)
    }

    @Test func verifiedStagedFilesAreNotRequested() async throws {
        let fixture = Fixture()
        try fixture.stage([0, 1])
        _ = try await fixture.install()
        #expect(fixture.source.requestedPaths == Array(Self.paths[2...]))
    }

    @Test func failureOnTheThirdFileKeepsTheFirstTwoAndTheRetryResumesThere() async throws {
        let fixture = Fixture()
        fixture.source.failOnce(Self.paths[2], at: .afterWritingHalf)
        do {
            _ = try await fixture.install()
            Issue.record("the install should fail")
        } catch let failure as ModelStoreFailure {
            guard case .download = failure else {
                Issue.record("unexpected failure \(failure)")
                return
            }
        }
        #expect(!fixture.exists(fixture.installDirectory))
        #expect(fixture.stagedFileVerifies(0))
        #expect(fixture.stagedFileVerifies(1))

        let firstCount = fixture.source.requests.count
        _ = try await fixture.install()
        #expect(Array(fixture.source.requestedPaths[firstCount...]) == Array(Self.paths[2...]))
        #expect(await fixture.store.verifyInstalled(Self.spec) == .verified(fixture.installDirectory))
    }

    @Test func wrongBytesFailTheInstallAndDiscardTheCache() async throws {
        let fixture = Fixture()
        let bad = Self.paths[1]
        fixture.source.serveWrongBytes(for: bad)
        await #expect(throws: ModelStoreFailure.integrity(.checksumMismatch(path: bad))) {
            _ = try await fixture.install()
        }
        #expect(!fixture.exists(fixture.installDirectory))
        #expect(!fixture.exists(fixture.staging.appending(path: bad)))
        #expect(fixture.source.discardedRepos == [Self.spec.repo])

        // The next install requests the rejected file again, with no staged copy or cached data to resume from.
        fixture.source.serveRightBytes(for: bad)
        let firstCount = fixture.source.requests.count
        _ = try await fixture.install()
        #expect(Array(fixture.source.requestedPaths[firstCount...]) == Array(Self.paths[1...]))
        #expect(await fixture.store.verifyInstalled(Self.spec) == .verified(fixture.installDirectory))
    }

    @Test func insufficientSpaceFailsBeforeAnyRequest() async throws {
        let fixture = Fixture()
        let large = ModelSpec(
            id: "large", repo: "halo-test/large", revision: Self.spec.revision,
            files: [ModelFile(path: "big.bin", size: 1_100_000_000, sha256: String(repeating: "0", count: 64))],
            license: "test", attribution: "test")
        let store = ModelStore(
            root: fixture.root, source: fixture.source, egress: ModelEgressPolicy(isOffline: false),
            availableCapacity: { _ in 1_500_000_000 })
        await #expect(
            throws: ModelStoreFailure.insufficientSpace(requiredBytes: 2_173_741_824, availableBytes: 1_500_000_000)
        ) {
            _ = try await store.install(large) { _, _ in }
        }
        #expect(fixture.source.requests.isEmpty)
    }

    @Test func cancellationKeepsStagingAndTheNextInstallRequestsOnlyUnfinishedFiles() async throws {
        let fixture = Fixture()
        let held = Self.paths[2]
        fixture.source.suspend(held)
        let store = fixture.store
        let task = Task { try await store.install(Self.spec) { _, _ in } }
        try await fixture.source.waitUntilSuspended(held)
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!fixture.exists(fixture.installDirectory))
        #expect(fixture.stagedFileVerifies(0))
        #expect(fixture.stagedFileVerifies(1))

        fixture.source.release(held)
        let firstCount = fixture.source.requests.count
        _ = try await fixture.install()
        #expect(Array(fixture.source.requestedPaths[firstCount...]) == Array(Self.paths[2...]))
    }

    @Test func rootIsExcludedFromBackup() async throws {
        let fixture = Fixture()
        _ = try await fixture.install()
        #expect(try fixture.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    // MARK: - verifyInstalled

    @Test func goodInstallVerifies() async throws {
        let fixture = Fixture()
        _ = try await fixture.install()
        #expect(await fixture.store.verifyInstalled(Self.spec) == .verified(fixture.installDirectory))
    }

    @Test func removeDeletesOnlyThatModelsInstallAndStaging() async throws {
        let fixture = Fixture()
        _ = try await fixture.install()
        let neighbor = fixture.root.appending(path: "keep.txt")
        try Data("keep".utf8).write(to: neighbor)
        try await fixture.store.remove(Self.spec)
        #expect(!fixture.exists(fixture.installDirectory))
        #expect(!fixture.exists(fixture.staging))
        #expect(fixture.exists(neighbor))
        #expect(await fixture.store.verifyInstalled(Self.spec) == .notInstalled)
    }

    @Test func nothingInstalledCreatesNothing() async {
        let fixture = Fixture()
        #expect(await fixture.store.verifyInstalled(Self.spec) == .notInstalled)
        #expect(!fixture.exists(fixture.root))
    }

    @Test func flippedByteIsCorruptAndTheNextInstallFetchesOnlyThatFile() async throws {
        let fixture = Fixture()
        _ = try await fixture.install()
        let bad = Self.paths[3]
        let url = fixture.installDirectory.appending(path: bad)
        var data = try Data(contentsOf: url)
        data[0] ^= 0x01
        try data.write(to: url)
        let extras = ["extra.txt", "junk/x.bin", "sub/extra.bin"]
        for extra in extras {
            let extraURL = fixture.installDirectory.appending(path: extra)
            try FileManager.default.createDirectory(
                at: extraURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("extra".utf8).write(to: extraURL)
        }

        #expect(await fixture.store.verifyInstalled(Self.spec) == .corrupt(.checksumMismatch(path: bad)))
        #expect(!fixture.exists(fixture.installDirectory))

        let firstCount = fixture.source.requests.count
        _ = try await fixture.install()
        #expect(Array(fixture.source.requestedPaths[firstCount...]) == [bad])
        #expect(await fixture.store.verifyInstalled(Self.spec) == .verified(fixture.installDirectory))
        for extra in extras + ["junk"] { #expect(!fixture.exists(fixture.installDirectory.appending(path: extra))) }
    }

    @Test func corruptInstallThatCannotMoveFailsBeforeAnyRequest() async throws {
        let fixture = Fixture()
        _ = try await fixture.install()
        let url = fixture.installDirectory.appending(path: Self.paths[0])
        var data = try Data(contentsOf: url)
        data[0] ^= 0x01
        try data.write(to: url)
        let stagingParent = fixture.staging.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: stagingParent, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stagingParent.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagingParent.path) }

        let firstCount = fixture.source.requests.count
        do {
            _ = try await fixture.install()
            Issue.record("the install should fail")
        } catch let failure as ModelStoreFailure {
            guard case .fileSystem = failure else {
                Issue.record("unexpected failure \(failure)")
                return
            }
        }
        #expect(fixture.source.requests.count == firstCount)
        #expect(fixture.exists(fixture.installDirectory))
    }

    @Test func symbolicLinkIsCorrupt() async throws {
        let fixture = Fixture()
        _ = try await fixture.install()
        let path = Self.paths[0]
        let link = fixture.installDirectory.appending(path: path)
        let target = fixture.root.appending(path: "elsewhere.bin")
        try FileManager.default.moveItem(at: link, to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        #expect(await fixture.store.verifyInstalled(Self.spec) == .corrupt(.notRegularFile(path: path)))
        #expect(!fixture.exists(fixture.installDirectory))
    }

    @Test func removeDeletesTheInstallAndStaging() async throws {
        let fixture = Fixture()
        _ = try await fixture.install()
        try fixture.stage([0])
        #expect(fixture.store.stagedByteCount(Self.spec) > 0)
        try await fixture.store.remove(Self.spec)
        #expect(!fixture.exists(fixture.installDirectory))
        #expect(fixture.store.stagedByteCount(Self.spec) == 0)
        #expect(await fixture.store.verifyInstalled(Self.spec) == .notInstalled)
    }

    // MARK: - stamps (add-llm-service D11)

    @Test func installWritesAStampOutsideTheInstallDirectory() async throws {
        let fixture = Fixture()
        let directory = try await fixture.install()
        let stampFile = ModelStoreLocation.stampFile(for: Self.spec, root: fixture.root)
        #expect(fixture.exists(stampFile))
        #expect(!stampFile.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/"))
        #expect(VerifiedStamp.read(from: stampFile)?.matches(spec: Self.spec, directory: directory) == true)
    }

    @Test func checkStampIsVerifiedWhenUntouchedAndNilAfterATouch() async throws {
        let fixture = Fixture()
        #expect(fixture.store.checkStamp(Self.spec) == nil)
        let directory = try await fixture.install()
        #expect(fixture.store.checkStamp(Self.spec) == .verified(directory))

        let file = directory.appending(path: Self.paths[1])
        let modified = try #require(
            try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        try FileManager.default.setAttributes(
            [.modificationDate: modified.addingTimeInterval(10)], ofItemAtPath: file.path)
        #expect(fixture.store.checkStamp(Self.spec) == nil)
    }

    @Test func verifyInstalledWritesAStampAndRemoveDeletesIt() async throws {
        let fixture = Fixture()
        let directory = try await fixture.install()
        let stampFile = ModelStoreLocation.stampFile(for: Self.spec, root: fixture.root)
        try FileManager.default.removeItem(at: stampFile)
        #expect(fixture.store.checkStamp(Self.spec) == nil)
        #expect(await fixture.store.verifyInstalled(Self.spec) == .verified(directory))
        #expect(fixture.store.checkStamp(Self.spec) == .verified(directory))

        try await fixture.store.remove(Self.spec)
        #expect(!fixture.exists(stampFile))
    }
}
