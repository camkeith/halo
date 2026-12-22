import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloModels

/// The app-wide dictation guard in `ResourceCoordinator` (add-llm-service D9): held from keyDown until 1 s after
/// settled, polled by the store's hashing, and published as a stream.
@Suite @MainActor struct ResourceCoordinatorGuardTests {
    /// A clock the test moves by hand.
    private final class FakeClock: Sendable {
        private let instant = Mutex(ContinuousClock.now)
        var now: ContinuousClock.Instant { instant.withLock { $0 } }
        func advance(_ duration: Duration) { instant.withLock { $0 += duration } }
    }

    /// One 12 MiB file, so an unpaused hash ends in well under the 300 ms the paused test waits.
    nonisolated private static let contents = [("big.bin", Data(repeating: 0x5A, count: 12 << 20))]
    nonisolated private static let spec = TestModels.spec("guard-model", contents)

    private final class Fixture: Sendable {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-guard-\(UUID().uuidString)")
        let clock = FakeClock()
        let source = FakeModelFileSource(
            files: Dictionary(uniqueKeysWithValues: ResourceCoordinatorGuardTests.contents))

        @MainActor func coordinator(realClock: Bool = false) -> ResourceCoordinator {
            let clock = clock
            var now: @Sendable () -> ContinuousClock.Instant = { clock.now }
            if realClock { now = { ContinuousClock.now } }
            return ResourceCoordinator(
                store: ModelStore(
                    root: root, source: source, egress: ModelEgressPolicy(isOffline: false),
                    availableCapacity: { _ in .max }),
                models: [ResourceCoordinatorGuardTests.spec], now: now)
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @Test func keyDownHoldsAndShouldPauseIsTrue() {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        #expect(!coordinator.isGuardHeld)
        #expect(!coordinator.shouldPause())
        coordinator.keyDown(session: UUID())
        #expect(coordinator.isGuardHeld)
        #expect(coordinator.shouldPause())
    }

    @Test func releasedOneSecondAfterSettled() {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        let session = UUID()
        coordinator.keyDown(session: session)
        fixture.clock.advance(.seconds(30))
        #expect(coordinator.isGuardHeld)

        coordinator.settled(session: session, at: fixture.clock.now)
        fixture.clock.advance(.milliseconds(999))
        #expect(coordinator.isGuardHeld)
        #expect(coordinator.shouldPause())
        fixture.clock.advance(.milliseconds(1))
        #expect(!coordinator.isGuardHeld)
        #expect(!coordinator.shouldPause())
    }

    /// A voice command's own rewrite starts as soon as its words are final (add-voice-commands D3).
    @Test func aZeroHoldOverReleasesAndPublishesAtOnce() async {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        var changes = coordinator.guardChanges().makeAsyncIterator()
        let command = UUID()
        coordinator.keyDown(session: command)
        #expect(await changes.next() == true)
        coordinator.settled(session: command, at: fixture.clock.now, holdOver: .zero)
        #expect(!coordinator.isGuardHeld)
        #expect(await changes.next() == false)

        // Another dictation keeps it held, and a dictation's own second is never cut short.
        let dictation = UUID()
        coordinator.keyDown(session: dictation)
        coordinator.keyDown(session: command)
        coordinator.settled(session: command, at: fixture.clock.now, holdOver: .zero)
        #expect(coordinator.isGuardHeld)
        coordinator.keyDown(session: command)
        coordinator.settled(session: dictation, at: fixture.clock.now)
        coordinator.settled(session: command, at: fixture.clock.now, holdOver: .zero)
        #expect(coordinator.isGuardHeld)
        fixture.clock.advance(.seconds(1))
        #expect(!coordinator.isGuardHeld)
    }

    @Test func verificationStartedWhileHeldWaitsForTheRelease() async throws {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        await coordinator.install(Self.spec.id)?.value
        let directory = ModelStoreLocation.installDirectory(for: Self.spec, root: fixture.root)
        #expect(coordinator.readiness[Self.spec.id] == .ready(directory))

        let session = UUID()
        coordinator.keyDown(session: session)
        let verifying = Task { await coordinator.verify(Self.spec.id) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(coordinator.readiness[Self.spec.id] == .verifying)

        coordinator.settled(session: session, at: fixture.clock.now - .seconds(1))
        #expect(!coordinator.isGuardHeld)
        await verifying.value
        #expect(coordinator.readiness[Self.spec.id] == .ready(directory))
    }

    @Test func streamYieldsHeldThenReleased() async {
        let fixture = Fixture()
        let coordinator = fixture.coordinator()
        var changes = coordinator.guardChanges().makeAsyncIterator()
        let session = UUID()
        coordinator.keyDown(session: session)
        #expect(await changes.next() == true)
        // A second overlapping session changes nothing; the release comes when the last one settles.
        let second = UUID()
        coordinator.keyDown(session: second)
        coordinator.settled(session: session, at: fixture.clock.now - .seconds(1))
        #expect(coordinator.isGuardHeld)
        coordinator.settled(session: second, at: fixture.clock.now - .seconds(1))
        #expect(await changes.next() == false)
    }

    @Test func streamReleasesAfterTheHoldOverOnTheRealClock() async {
        let fixture = Fixture()
        let coordinator = fixture.coordinator(realClock: true)
        var changes = coordinator.guardChanges().makeAsyncIterator()
        let session = UUID()
        coordinator.keyDown(session: session)
        #expect(await changes.next() == true)
        let settled = ContinuousClock.now
        coordinator.settled(session: session, at: settled)
        #expect(coordinator.isGuardHeld)
        #expect(await changes.next() == false)
        #expect(ContinuousClock.now - settled >= .seconds(1))
    }
}
