import CryptoKit
import Foundation
import HaloCore
import Testing

@testable import HaloModels

/// `ResourceCoordinator` against `FakeModelFileSource`, each test in its own temporary root.
@Suite @MainActor struct ResourceCoordinatorTests {
    /// The last file is one byte, so while it is suspended the fake's half-written bytes add nothing to progress.
    nonisolated private static let contents: [(path: String, data: Data)] = [
        ("a.bin", 100), ("sub/b.bin", 2048), ("c.bin", 1),
    ]
    .enumerated().map { index, entry in
        (entry.0, Data((0..<entry.1).map { UInt8(truncatingIfNeeded: $0 &* (index + 5) &+ index) }))
    }

    nonisolated private static let spec = makeSpec(contents)

    /// The same files with a 32 MiB first file, so two verifications of one install overlap while hashing it.
    nonisolated private static let slowContents = [("a.bin", Data(repeating: 0xA5, count: 32 << 20))] + contents[1...]

    nonisolated private static func makeSpec(_ contents: [(path: String, data: Data)]) -> ModelSpec {
        ModelSpec(
            id: "test-coordinated",
            repo: "halo-test/coordinated",
            revision: "0123456789abcdef0123456789abcdef01234567",
            files: contents.map { path, data in
                ModelFile(
                    path: path, size: Int64(data.count),
                    sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            },
            license: "test",
            attribution: "test"
        )
    }

    private static var paths: [String] { spec.files.map(\.path) }
    private static var id: ModelSpec.ID { spec.id }

    /// A temporary root, the fake source and a store with unlimited space. The root is removed afterwards.
    private final class Fixture: Sendable {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-coordinator-\(UUID().uuidString)")
        let contents: [(path: String, data: Data)]
        let spec: ModelSpec
        let source: FakeModelFileSource
        var store: ModelStore {
            ModelStore(
                root: root, source: source, egress: ModelEgressPolicy(isOffline: false),
                availableCapacity: { _ in .max })
        }
        var installDirectory: URL { ModelStoreLocation.installDirectory(for: spec, root: root) }
        var staging: URL { ModelStoreLocation.stagingDirectory(for: spec, root: root) }

        init(contents: [(path: String, data: Data)] = ResourceCoordinatorTests.contents) {
            self.contents = contents
            spec = ResourceCoordinatorTests.makeSpec(contents)
            source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: contents))
        }

        @MainActor func coordinator() -> ResourceCoordinator {
            ResourceCoordinator(store: store, models: [spec])
        }

        /// Writes the files at `indices` into `directory`, the byte at `flipping` changed, without the source.
        func write(_ indices: [Int], into directory: URL, flipping: Int? = nil) throws {
            for index in indices {
                var (path, data) = contents[index]
                if index == flipping { data[0] ^= 0x01 }
                let url = directory.appending(path: path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    /// Polls the readiness of the test model every 5 ms until `condition` holds or 5 s pass.
    private func eventually(
        _ coordinator: ResourceCoordinator, _ condition: (ModelReadiness?) -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if condition(coordinator.readiness[Self.id]) { return true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return condition(coordinator.readiness[Self.id])
    }

    // MARK: - install

    @Test func initialReadinessIsMissingForEveryRegistryModel() {
        let fixture = Fixture()
        let coordinator = ResourceCoordinator(store: fixture.store)
        #expect(coordinator.readiness == Dictionary(uniqueKeysWithValues: ModelRegistry.all.map { ($0.id, .missing) }))
    }

    @Test func installReportsDownloadingThenReady() async throws {
        let fixture = Fixture()
        let held = Self.paths[2]
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        coordinator.install(Self.id)
        try await fixture.source.waitUntilSuspended(held)

        let finished = Self.spec.files[0].size + Self.spec.files[1].size
        let downloading = ModelReadiness.downloading(completedBytes: finished, totalBytes: Self.spec.totalBytes)
        #expect(try await eventually(coordinator) { $0 == downloading })

        fixture.source.release(held)
        #expect(try await eventually(coordinator) { $0 == .ready(fixture.installDirectory) })
        try await Task.sleep(for: .milliseconds(5))
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
    }

    @Test func secondInstallCallWhileRunningMakesNoExtraRequests() async throws {
        let fixture = Fixture()
        let held = Self.paths[2]
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        coordinator.install(Self.id)
        coordinator.install(Self.id)
        try await fixture.source.waitUntilSuspended(held)
        coordinator.install(Self.id)
        fixture.source.release(held)

        #expect(try await eventually(coordinator) { $0 == .ready(fixture.installDirectory) })
        #expect(fixture.source.requestedPaths == Self.paths)
    }

    @Test func failedDownloadEndsFailed() async throws {
        let fixture = Fixture()
        fixture.source.failOnce(Self.paths[1], at: .beforeWriting)
        let coordinator = fixture.coordinator()
        coordinator.install(Self.id)

        #expect(
            try await eventually(coordinator) {
                if case .failed(.download) = $0 { true } else { false }
            })
    }

    @Test func cancelEndsMissingAndTheNextInstallRequestsOnlyUnfinishedFiles() async throws {
        let fixture = Fixture()
        let held = Self.paths[2]
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        coordinator.install(Self.id)
        try await fixture.source.waitUntilSuspended(held)
        #expect(
            try await eventually(coordinator) {
                if case .downloading = $0 { true } else { false }
            })

        coordinator.cancel(Self.id)
        #expect(try await eventually(coordinator) { $0 == .missing })
        #expect(!FileManager.default.fileExists(atPath: fixture.installDirectory.path))

        fixture.source.release(held)
        let firstCount = fixture.source.requests.count
        coordinator.install(Self.id)
        #expect(try await eventually(coordinator) { $0 == .ready(fixture.installDirectory) })
        #expect(Array(fixture.source.requestedPaths[firstCount...]) == [held])
    }

    @Test func installRightAfterCancelStartsANewInstall() async throws {
        let fixture = Fixture()
        let held = Self.paths[2]
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        let first = coordinator.install(Self.id)
        try await fixture.source.waitUntilSuspended(held)
        let firstCount = fixture.source.requests.count

        coordinator.cancel(Self.id)
        let second = coordinator.install(Self.id)
        #expect(second != nil && second != first)
        fixture.source.release(held)
        await second?.value
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
        #expect(Array(fixture.source.requestedPaths[firstCount...]) == [held])
    }

    // MARK: - remove

    @Test func removeDeletesTheInstallAndStagingAndLeavesANeighbor() async throws {
        let fixture = Fixture()
        try fixture.write([0, 1, 2], into: fixture.installDirectory)
        try fixture.write([0], into: fixture.staging)
        let neighbor = fixture.root.appending(path: "keep.txt")
        try Data("keep".utf8).write(to: neighbor)
        let coordinator = fixture.coordinator()
        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))

        await coordinator.remove(Self.id)
        #expect(coordinator.readiness[Self.id] == .missing)
        #expect(!FileManager.default.fileExists(atPath: fixture.installDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.staging.path))
        #expect(FileManager.default.fileExists(atPath: neighbor.path))
        #expect(fixture.source.requests.isEmpty)
    }

    @Test func removeCancelsARunningInstall() async throws {
        let fixture = Fixture()
        let held = Self.paths[2]
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        coordinator.install(Self.id)
        try await fixture.source.waitUntilSuspended(held)
        #expect(
            try await eventually(coordinator) {
                if case .downloading = $0 { true } else { false }
            })

        await coordinator.remove(Self.id)
        #expect(coordinator.readiness[Self.id] == .missing)
        #expect(!FileManager.default.fileExists(atPath: fixture.installDirectory.path))
        fixture.source.release(held)
        try await Task.sleep(for: .milliseconds(20))
        #expect(coordinator.readiness[Self.id] == .missing)
    }

    @Test func removeDuringRefreshDoesNotRestoreReady() async throws {
        let fixture = Fixture(contents: Self.slowContents)
        try fixture.write([0, 1, 2], into: fixture.installDirectory)
        let coordinator = fixture.coordinator()
        let refreshing = Task { await coordinator.refresh() }
        while coordinator.readiness[Self.id] != .verifying { await Task.yield() }
        await coordinator.remove(Self.id)
        await refreshing.value
        #expect(coordinator.readiness[Self.id] == .missing)
        #expect(!FileManager.default.fileExists(atPath: fixture.installDirectory.path))
    }

    // MARK: - refresh

    @Test func refreshReportsReadyForAnIntactInstall() async throws {
        let fixture = Fixture()
        try fixture.write([0, 1, 2], into: fixture.installDirectory)
        let coordinator = fixture.coordinator()
        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
        #expect(fixture.source.requests.isEmpty)
    }

    @Test func refreshReportsMissingWhenNothingIsInstalled() async {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == .missing)
        #expect(fixture.source.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
    }

    @Test func refreshReportsAFlippedByteAsAnIntegrityFailure() async throws {
        let fixture = Fixture()
        try fixture.write([0, 1, 2], into: fixture.installDirectory, flipping: 1)
        let coordinator = fixture.coordinator()
        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == .failed(.integrity(.checksumMismatch(path: Self.paths[1]))))
        #expect(fixture.source.requests.isEmpty)
    }

    @Test func interruptedInstallIsMissingAfterRelaunchAndStagingIsUntouched() async throws {
        let fixture = Fixture()
        try fixture.write([0], into: fixture.staging)
        let (partialPath, partialData) = Self.contents[1]
        let partial = fixture.staging.appending(path: partialPath)
        try FileManager.default.createDirectory(
            at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try partialData.prefix(partialData.count / 2).write(to: partial)
        let before = try Self.snapshot(fixture.staging)

        let coordinator = fixture.coordinator()
        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == .missing)
        #expect(fixture.source.requests.isEmpty)
        #expect(try Self.snapshot(fixture.staging) == before)
    }

    @Test func refreshLeavesARunningInstallAlone() async throws {
        let fixture = Fixture()
        let held = Self.paths[2]
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        coordinator.install(Self.id)
        try await fixture.source.waitUntilSuspended(held)
        let finished = Self.spec.files[0].size + Self.spec.files[1].size
        let downloading = ModelReadiness.downloading(completedBytes: finished, totalBytes: Self.spec.totalBytes)
        #expect(try await eventually(coordinator) { $0 == downloading })

        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == downloading)

        fixture.source.release(held)
        #expect(try await eventually(coordinator) { $0 == .ready(fixture.installDirectory) })
    }

    @Test func installDuringRefreshOfACorruptInstallRequestsOnlyTheBadFile() async throws {
        let fixture = Fixture(contents: Self.slowContents)
        try fixture.write([0, 1, 2], into: fixture.installDirectory, flipping: 1)
        let coordinator = fixture.coordinator()
        let refreshing = Task { await coordinator.refresh() }
        while coordinator.readiness[Self.id] == .missing { await Task.yield() }
        // Starts the install's own check a few ms into the refresh's hashing of the 32 MiB file.
        try await Task.sleep(for: .milliseconds(5))
        let installing = coordinator.install(Self.id)
        await refreshing.value
        await installing?.value

        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
        #expect(fixture.source.requestedPaths == [Self.paths[1]])
    }

    @Test func concurrentRefreshesOfACorruptInstallKeepTheGoodFiles() async throws {
        let fixture = Fixture(contents: Self.slowContents)
        try fixture.write([0, 1, 2], into: fixture.installDirectory, flipping: 1)
        let coordinator = fixture.coordinator()
        let first = Task { await coordinator.refresh() }
        while coordinator.readiness[Self.id] == .missing { await Task.yield() }
        // The second refresh starts a few ms into the first one's hashing of the 32 MiB file.
        try await Task.sleep(for: .milliseconds(5))
        await coordinator.refresh()
        await first.value
        #expect(!FileManager.default.fileExists(atPath: fixture.installDirectory.path))

        await coordinator.install(Self.id)?.value
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
        #expect(fixture.source.requestedPaths == [Self.paths[1]])
    }

    // MARK: - installCompletions (add-model-self-test D6)

    @Test("installCompletions counts a completed install") func installCompletionsCountsACompletedInstall()
        async throws
    {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        #expect(coordinator.installCompletions[Self.id] == nil)
        await coordinator.install(Self.id)?.value
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
        #expect(coordinator.installCompletions[Self.id] == 1)

        // An install call for a model that is already ready returns early and counts nothing.
        #expect(coordinator.install(Self.id) == nil)
        #expect(coordinator.installCompletions[Self.id] == 1)
    }

    @Test("installCompletions ignores refresh and verify") func installCompletionsIgnoresRefreshAndVerify()
        async throws
    {
        let fixture = Fixture()
        try fixture.write([0, 1, 2], into: fixture.installDirectory)
        let coordinator = fixture.coordinator()
        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
        await coordinator.verify(Self.id)
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
        #expect(coordinator.installCompletions[Self.id] == nil)
        #expect(fixture.source.requests.isEmpty)
    }

    @Test("installCompletions ignores a failed or cancelled install")
    func installCompletionsIgnoresAFailedOrCancelledInstall() async throws {
        let fixture = Fixture()
        fixture.source.failOnce(Self.paths[1], at: .beforeWriting)
        let coordinator = fixture.coordinator()
        await coordinator.install(Self.id)?.value
        #expect(
            {
                if case .failed(.download) = coordinator.readiness[Self.id] { true } else { false }
            }())
        #expect(coordinator.installCompletions[Self.id] == nil)

        let held = Self.paths[2]
        fixture.source.suspend(held)
        let cancelled = coordinator.install(Self.id)
        try await fixture.source.waitUntilSuspended(held)
        coordinator.cancel(Self.id)
        #expect(try await eventually(coordinator) { $0 == .missing })
        fixture.source.release(held)
        await cancelled?.value
        #expect(coordinator.readiness[Self.id] == .missing)
        #expect(coordinator.installCompletions[Self.id] == nil)
    }

    @Test("installCompletions counts a redownload") func installCompletionsCountsARedownload() async throws {
        let fixture = Fixture()
        try fixture.write([0, 1, 2], into: fixture.installDirectory)
        let coordinator = fixture.coordinator()
        await coordinator.refresh()
        #expect(coordinator.installCompletions[Self.id] == nil)

        await coordinator.redownload(Self.id)?.value
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
        #expect(coordinator.installCompletions[Self.id] == 1)
    }

    // MARK: - registration and stamps (add-llm-service D11, D12)

    @Test func registeredSpecReadsMissingThenReadyAfterInstall() async throws {
        let fixture = Fixture()
        let coordinator = ResourceCoordinator(store: fixture.store, models: [])
        #expect(coordinator.readiness[Self.id] == nil)
        coordinator.register([fixture.spec])
        coordinator.register([fixture.spec])
        #expect(coordinator.readiness[Self.id] == .missing)

        await coordinator.install(Self.id)?.value
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))
    }

    @Test func refreshTrustsAMatchingStampAndHashesAfterAMismatch() async throws {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        await coordinator.install(Self.id)?.value
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))

        // Different bytes of the same size, written in place (same inode) with the modification time restored.
        let file = fixture.installDirectory.appending(path: Self.paths[0])
        var info = stat()
        #expect(lstat(file.path, &info) == 0)
        let descriptor = open(file.path, O_WRONLY)
        #expect(descriptor >= 0)
        let changed = Data(Self.contents[0].data.map { $0 ^ 0xFF })
        let written = changed.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
        var times = [info.st_atimespec, info.st_mtimespec]
        #expect(futimens(descriptor, &times) == 0)
        close(descriptor)
        #expect(written == changed.count)
        var after = stat()
        #expect(lstat(file.path, &after) == 0)
        #expect(after.st_ino == info.st_ino)

        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == .ready(fixture.installDirectory))

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: file.path)
        await coordinator.refresh()
        #expect(coordinator.readiness[Self.id] == .failed(.integrity(.checksumMismatch(path: Self.paths[0]))))
        #expect(fixture.source.requestedPaths == Self.paths)
    }

    /// Every regular file under `directory`, by relative path, with its bytes.
    private static func snapshot(_ directory: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let manager = FileManager.default
        for path in try manager.subpathsOfDirectory(atPath: directory.path) {
            let url = directory.appending(path: path)
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                files[path] = try Data(contentsOf: url)
            }
        }
        return files
    }
}
