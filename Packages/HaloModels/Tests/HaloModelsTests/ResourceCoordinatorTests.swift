import CryptoKit
import Foundation
import HaloCore
import HaloModels
import Testing

/// `ResourceCoordinator` against `FakeModelFileSource`, each test in its own temporary root.
@Suite @MainActor struct ResourceCoordinatorTests {
    /// The last file is one byte, so while it is suspended the fake's half-written bytes add nothing to progress.
    nonisolated private static let contents: [(path: String, data: Data)] = [
        ("a.bin", 100), ("sub/b.bin", 2048), ("c.bin", 1),
    ]
    .enumerated().map { index, entry in
        (entry.0, Data((0..<entry.1).map { UInt8(truncatingIfNeeded: $0 &* (index + 5) &+ index) }))
    }

    nonisolated private static let spec = ModelSpec(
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

    private static var paths: [String] { spec.files.map(\.path) }
    private static var id: ModelSpec.ID { spec.id }

    /// A temporary root, the fake source and a store with unlimited space. The root is removed afterwards.
    private final class Fixture: Sendable {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-coordinator-\(UUID().uuidString)")
        let source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: ResourceCoordinatorTests.contents))
        var store: ModelStore { ModelStore(root: root, source: source, availableCapacity: { _ in .max }) }
        var installDirectory: URL {
            ModelStoreLocation.installDirectory(for: ResourceCoordinatorTests.spec, root: root)
        }
        var staging: URL { ModelStoreLocation.stagingDirectory(for: ResourceCoordinatorTests.spec, root: root) }

        @MainActor func coordinator() -> ResourceCoordinator {
            ResourceCoordinator(store: store, models: [ResourceCoordinatorTests.spec])
        }

        /// Writes the files at `indices` into `directory`, the byte at `flipping` changed, without the source.
        func write(_ indices: [Int], into directory: URL, flipping: Int? = nil) throws {
            for index in indices {
                var (path, data) = ResourceCoordinatorTests.contents[index]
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
        let deadline = ContinuousClock.now + .seconds(5)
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
        #expect(
            coordinator.readiness == [ModelRegistry.parakeetUltra.id: .missing, ModelRegistry.s1MiniQ4KM.id: .missing])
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
