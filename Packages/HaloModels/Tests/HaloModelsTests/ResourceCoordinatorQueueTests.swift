import CryptoKit
import Foundation
import HaloCore
import Testing

@testable import HaloModels

/// Test models with known bytes, shared by the queue and guard suites.
enum TestModels {
    static func contents(_ prefix: String, sizes: [Int]) -> [(path: String, data: Data)] {
        sizes.enumerated().map { index, size in
            ("\(prefix)\(index + 1).bin", Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* (index + 7) &+ 3) }))
        }
    }

    static func spec(_ id: String, _ contents: [(path: String, data: Data)]) -> ModelSpec {
        ModelSpec(
            id: id,
            repo: "halo-test/\(id)",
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
}

/// The download queue (add-llm-service D12): one download at a time, pause and resume, persistence, refusals.
@Suite @MainActor struct ResourceCoordinatorQueueTests {
    nonisolated private static let aContents = TestModels.contents("a", sizes: [100, 2048, 1])
    nonisolated private static let bContents = TestModels.contents("b", sizes: [300, 1])
    nonisolated private static let allContents = aContents + bContents
    nonisolated private static let a = TestModels.spec("queue-a", aContents)
    nonisolated private static let b = TestModels.spec("queue-b", bContents)

    /// A temporary root, one fake source serving both models, and a private defaults suite. Both are removed after.
    private final class Fixture: @unchecked Sendable {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-queue-\(UUID().uuidString)")
        let suiteName = "halo-queue-\(UUID().uuidString)"
        let defaults: UserDefaults
        let source = FakeModelFileSource(
            files: Dictionary(uniqueKeysWithValues: ResourceCoordinatorQueueTests.allContents))
        let freeBytes: Int64

        init(freeBytes: Int64 = .max) {
            self.freeBytes = freeBytes
            defaults = UserDefaults(suiteName: suiteName)!
        }

        var store: ModelStore {
            let free = freeBytes
            return ModelStore(
                root: root, source: source, egress: ModelEgressPolicy(isOffline: false),
                availableCapacity: { _ in free })
        }

        func installDirectory(_ spec: ModelSpec) -> URL { ModelStoreLocation.installDirectory(for: spec, root: root) }

        @MainActor func coordinator(models: [ModelSpec] = [a, b]) -> ResourceCoordinator {
            ResourceCoordinator(store: store, models: models, defaults: defaults)
        }

        deinit {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Polls the readiness of `id` every 5 ms until `condition` holds or 5 s pass.
    private func eventually(
        _ coordinator: ResourceCoordinator, _ id: ModelSpec.ID, _ condition: (ModelReadiness?) -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if condition(coordinator.readiness[id]) { return true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return condition(coordinator.readiness[id])
    }

    private static func isDownloading(_ state: ModelReadiness?) -> Bool {
        if case .downloading = state { true } else { false }
    }

    @Test func secondEnqueueReadsQueuedOneAndStartsAfterTheFirst() async throws {
        let fixture = Fixture()
        let held = Self.a.files[2].path
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        #expect(coordinator.enqueue(Self.a.id) == nil)
        try await fixture.source.waitUntilSuspended(held)
        #expect(coordinator.enqueue(Self.b.id) == nil)

        #expect(try await eventually(coordinator, Self.a.id, Self.isDownloading))
        #expect(coordinator.readiness[Self.b.id] == .queued(position: 1))
        #expect(!fixture.source.requestedPaths.contains { $0.hasPrefix("b") })

        fixture.source.release(held)
        #expect(try await eventually(coordinator, Self.b.id) { $0 == .ready(fixture.installDirectory(Self.b)) })
        #expect(coordinator.readiness[Self.a.id] == .ready(fixture.installDirectory(Self.a)))
        #expect(fixture.source.requestedPaths == Self.a.files.map(\.path) + Self.b.files.map(\.path))
    }

    @Test func pauseThenResumeRequestsOnlyTheRemainingFiles() async throws {
        let fixture = Fixture()
        let held = Self.a.files[1].path
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        coordinator.enqueue(Self.a.id)
        coordinator.enqueue(Self.b.id)
        try await fixture.source.waitUntilSuspended(held)

        coordinator.pause(Self.a.id)
        #expect(
            try await eventually(coordinator, Self.a.id) {
                if case .paused(let kept, let total) = $0 {
                    kept >= Self.a.files[0].size && total == Self.a.totalBytes
                } else {
                    false
                }
            })
        // The paused head gives way: the next entry runs.
        #expect(try await eventually(coordinator, Self.b.id) { $0 == .ready(fixture.installDirectory(Self.b)) })
        let kept = coordinator.stagedByteCount(Self.a.id)
        #expect(coordinator.readiness[Self.a.id] == .paused(completedBytes: kept, totalBytes: Self.a.totalBytes))

        fixture.source.release(held)
        let before = fixture.source.requests.count
        #expect(coordinator.resume(Self.a.id) == nil)
        #expect(try await eventually(coordinator, Self.a.id) { $0 == .ready(fixture.installDirectory(Self.a)) })
        #expect(Array(fixture.source.requestedPaths[before...]) == [Self.a.files[1].path, Self.a.files[2].path])
    }

    @Test func relaunchReadsPausedAndRequestsNothingUntilResume() async throws {
        let fixture = Fixture()
        let held = Self.a.files[1].path
        fixture.source.suspend(held)
        let first = fixture.coordinator()
        first.enqueue(Self.a.id)
        first.enqueue(Self.b.id)
        try await fixture.source.waitUntilSuspended(held)
        let requestsAtQuit = fixture.source.requests.count

        // A relaunch: a new coordinator over the same defaults; `b` is registered at run time.
        let relaunched = fixture.coordinator(models: [Self.a])
        relaunched.register([Self.b])
        #expect(
            relaunched.readiness[Self.a.id]
                == .paused(completedBytes: relaunched.stagedByteCount(Self.a.id), totalBytes: Self.a.totalBytes))
        #expect(relaunched.readiness[Self.b.id] == .paused(completedBytes: 0, totalBytes: Self.b.totalBytes))
        await relaunched.refresh()
        #expect(relaunched.readiness[Self.b.id] == .paused(completedBytes: 0, totalBytes: Self.b.totalBytes))

        // The earlier process stops (its download is cancelled); the relaunched one has requested nothing.
        first.cancel(Self.a.id)
        first.cancel(Self.b.id)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.source.requests.count == requestsAtQuit)

        fixture.source.release(held)
        relaunched.resume(Self.a.id)
        #expect(try await eventually(relaunched, Self.a.id) { $0 == .ready(fixture.installDirectory(Self.a)) })
        #expect(
            Array(fixture.source.requestedPaths[requestsAtQuit...]) == [Self.a.files[1].path, Self.a.files[2].path])
        #expect(relaunched.readiness[Self.b.id] == .paused(completedBytes: 0, totalBytes: Self.b.totalBytes))
    }

    @Test func networkErrorReadsFailedWithKeptBytesAndTheNextEntryStarts() async throws {
        let fixture = Fixture()
        fixture.source.failOnce(Self.a.files[1].path, at: .beforeWriting)
        let coordinator = fixture.coordinator()
        coordinator.enqueue(Self.a.id)
        coordinator.enqueue(Self.b.id)

        #expect(
            try await eventually(coordinator, Self.a.id) {
                if case .failed(.download) = $0 { true } else { false }
            })
        #expect(coordinator.stagedByteCount(Self.a.id) == Self.a.files[0].size)
        #expect(try await eventually(coordinator, Self.b.id) { $0 == .ready(fixture.installDirectory(Self.b)) })

        let before = fixture.source.requests.count
        coordinator.resume(Self.a.id)
        #expect(try await eventually(coordinator, Self.a.id) { $0 == .ready(fixture.installDirectory(Self.a)) })
        #expect(Array(fixture.source.requestedPaths[before...]) == [Self.a.files[1].path, Self.a.files[2].path])
    }

    @Test func fullDiskDuringTheDownloadReadsInsufficientSpace() async throws {
        let fixture = Fixture()
        fixture.source.failOnce(Self.a.files[1].path, at: .outOfSpace)
        let coordinator = fixture.coordinator()
        coordinator.enqueue(Self.a.id)
        #expect(
            try await eventually(coordinator, Self.a.id) {
                if case .failed(.insufficientSpace) = $0 { true } else { false }
            })
        #expect(coordinator.stagedByteCount(Self.a.id) >= Self.a.files[0].size)
    }

    @Test func freeSpaceBelowTheSizeRefusesBeforeAnyRequest() async throws {
        let fixture = Fixture(freeBytes: 10)
        let coordinator = fixture.coordinator()
        #expect(
            coordinator.enqueue(Self.a.id)
                == .insufficientSpace(requiredBytes: Self.a.totalBytes, availableBytes: 10))
        #expect(coordinator.readiness[Self.a.id] == .missing)
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.source.requests.isEmpty)
        #expect(fixture.coordinator().readiness[Self.a.id] == .missing)
    }

    /// MODELS-8: a Download press on a queued or paused model (Settings › Dictionary's word boosting, a Models row)
    /// goes back through the queue behind the running download instead of starting a second transfer beside it.
    @Test func aDownloadRequestForAQueuedOrPausedModelKeepsOneDownloadAtATime() async throws {
        let fixture = Fixture()
        let held = Self.a.files[1].path
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        coordinator.enqueue(Self.a.id)
        coordinator.enqueue(Self.b.id)
        try await fixture.source.waitUntilSuspended(held)
        #expect(coordinator.readiness[Self.b.id] == .queued(position: 1))

        // Queued: the press leaves it in place.
        coordinator.requestDownload(Self.b.id)
        #expect(coordinator.readiness[Self.b.id] == .queued(position: 1))
        // Paused: the press un-pauses it behind the running download.
        coordinator.pause(Self.b.id)
        #expect(coordinator.readiness[Self.b.id] == .paused(completedBytes: 0, totalBytes: Self.b.totalBytes))
        coordinator.requestDownload(Self.b.id)
        #expect(coordinator.readiness[Self.b.id] == .queued(position: 1))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!fixture.source.requestedPaths.contains { $0.hasPrefix("b") })

        // When the running download finishes, the queue starts the next one.
        fixture.source.release(held)
        #expect(try await eventually(coordinator, Self.b.id) { $0 == .ready(fixture.installDirectory(Self.b)) })
        #expect(fixture.source.requestedPaths == Self.a.files.map(\.path) + Self.b.files.map(\.path))
    }

    /// A ready copy downloads again, and a model the queue does not hold installs at once (the Models pane's rows).
    @Test func aDownloadRequestOutsideTheQueueInstallsOrRepairs() async throws {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        coordinator.requestDownload(Self.a.id)
        #expect(try await eventually(coordinator, Self.a.id) { $0 == .ready(fixture.installDirectory(Self.a)) })
        let before = fixture.source.requests.count
        coordinator.requestDownload(Self.a.id)
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while fixture.source.requests.count < before + Self.a.files.count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(Array(fixture.source.requestedPaths[before...]) == Self.a.files.map(\.path))
        #expect(try await eventually(coordinator, Self.a.id) { $0 == .ready(fixture.installDirectory(Self.a)) })
    }

    @Test func cancelLeavesTheQueueAndKeepsStagedBytes() async throws {
        let fixture = Fixture()
        let held = Self.a.files[1].path
        fixture.source.suspend(held)
        let coordinator = fixture.coordinator()
        coordinator.enqueue(Self.a.id)
        coordinator.enqueue(Self.b.id)
        try await fixture.source.waitUntilSuspended(held)

        coordinator.cancel(Self.b.id)
        #expect(coordinator.readiness[Self.b.id] == .missing)
        coordinator.cancel(Self.a.id)
        #expect(try await eventually(coordinator, Self.a.id) { $0 == .missing })
        #expect(coordinator.stagedByteCount(Self.a.id) >= Self.a.files[0].size)
        fixture.source.release(held)
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.readiness[Self.b.id] == .missing)
        #expect(fixture.coordinator().readiness == [Self.a.id: .missing, Self.b.id: .missing])
    }
}
