import Foundation
import HaloCore
import HaloData
import HaloModels
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The idle read of the resident snapshot (add-graph-view 2.1, O9): once per launch, after a visible minute, and only
/// while nothing else needs the Mac.
@Suite(.timeLimit(.minutes(1))) @MainActor struct GraphWarmUpTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private final class Resources: LanguageModelInstalls {
        var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
        var isGuardHeld: Bool { false }
        func register(_ specs: [ModelSpec]) {}
        func guardChanges() -> AsyncStream<Bool> { AsyncStream { _ in } }
    }

    /// Counts how often the reader asked to go on: once before each page.
    private final class Pages: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    /// Counts the attempt's own questions about the Mac: one when it starts, then one before each page.
    @MainActor private final class Asks {
        private(set) var count = 0
        var changed: (Int) -> Void = { _ in }
        func add() {
            count += 1
            changed(count)
        }
    }

    @MainActor private struct Setup {
        let fixture: LibraryTestStore
        let library: LibraryWindowModel
        let reader: GraphStore
        let pages: Pages
        let clock: TestClock
        let gate: NotesWorkGate
        let warmUp: GraphWarmUp
        let settings: GraphWindowSettings
    }

    /// A note with `links` notes that link to it in an open library, with the warm-up attached and the window not
    /// visible yet.
    private func setUp(
        tight: Bool = false, lowBattery: Bool = false, meeting: Bool = false, opened: Bool = true, links: Int = 1,
        asks: Asks? = nil
    ) async throws -> Setup {
        let fixture = try await LibraryTestStore()
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        for index in 0..<links {
            _ = try await store.createNote(title: "Journal \(index)", body: "[[Plan]]", at: start)
        }
        let library = LibraryWindowModel(
            store: store, registry: .init(shipped: LibrarySectionRegistry.shipping.shipped.union([.notes, .graph])),
            defaults: LibraryTestStore.defaults())
        if opened { await library.storeOpened() }
        let pages = Pages()
        let reader = GraphStore(store: store, wait: { pages.add() })
        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let settings = GraphWindowSettings()
        let warmUp = GraphWarmUp(
            store: store,
            admission: GraphCanvasAdmission(
                gate: gate, resources: Resources(), isRecordingMeeting: { meeting }),
            library: library,
            conditions: .init(
                memoryIsTight: {
                    MainActor.assumeIsolated { if let asks { asks.add() } }
                    return tight
                }, batteryIsLow: { lowBattery }), clock: clock)
        warmUp.attach(reader: reader, settings: settings)
        return Setup(
            fixture: fixture, library: library, reader: reader, pages: pages, clock: clock, gate: gate,
            warmUp: warmUp, settings: settings)
    }

    @Test func readsOnceAfterAVisibleMinuteAndTheFirstVisitReusesIt() async throws {
        let setup = try await setUp()
        defer { setup.fixture.remove() }
        let (warmUp, clock) = (setup.warmUp, setup.clock)
        #expect(clock.sleepers == 0)
        warmUp.setWindowVisible(true)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .seconds(59))
        #expect(warmUp.outcome == nil)

        // Hiding the window starts the minute over.
        warmUp.setWindowVisible(false)
        try await waitUntil { clock.sleepers == 0 }
        warmUp.setWindowVisible(true)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .seconds(59))
        try await Task.sleep(for: .milliseconds(50))
        #expect(warmUp.outcome == nil)
        #expect(await setup.reader.hasResidentSnapshot == false)
        clock.advance(by: .seconds(1))
        try await waitUntil { warmUp.outcome != nil }
        #expect(warmUp.outcome == .warmed)
        #expect(await setup.reader.hasResidentSnapshot)

        // The first visit asks for the same scope and dates, so it reads no page of its own.
        let model = GraphSectionModel(store: setup.fixture.store, reader: setup.reader)
        var state = setup.library.state
        state.select(.section(.graph))
        let request = GraphSectionModel.Request(state, time: setup.settings.globalTime(in: state), focus: nil)
        let reading = Task { await model.observe(request) }
        defer {
            reading.cancel()
            model.clear()
        }
        try await waitUntil {
            if case .ready(let content) = model.phase(for: request) { content.nodes.count == 2 } else { false }
        }
        // The background read asks its own permit, never the reader's wait.
        #expect(setup.pages.value == 0)

        // One attempt per launch, even after the snapshot is gone.
        await setup.reader.invalidate()
        warmUp.setWindowVisible(false)
        warmUp.setWindowVisible(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(clock.sleepers == 0)
    }

    @Test func aLibraryChangeOrMemoryPressureEvictsTheSnapshot() async throws {
        let setup = try await setUp()
        defer { setup.fixture.remove() }
        let scope = GraphEvidenceScope(notes: .all, meetings: .all)
        let always: @Sendable () async -> Bool = { true }
        #expect(try await setup.reader.warm(scope: scope, time: .during(nil), mayProceed: always))
        #expect(await setup.reader.hasResidentSnapshot)
        // Nothing left to do while a snapshot is resident.
        #expect(try await setup.reader.warm(scope: scope, time: .during(nil), mayProceed: always) == false)
        await setup.reader.evict()
        #expect(await setup.reader.hasResidentSnapshot == false)

        #expect(try await setup.reader.warm(scope: scope, time: .during(nil), mayProceed: always))
        _ = try await setup.fixture.store.createNote(title: "Later", body: "[[Plan]]", at: start)
        try await waitUntil { await setup.reader.hasResidentSnapshot == false }
    }

    @Test(arguments: [GraphWarmUp.Outcome.dictating, .meeting, .pressure, .battery, .locked])
    func skipsWhileTheMacIsNeededElsewhere(_ reason: GraphWarmUp.Outcome) async throws {
        let setup = try await setUp(
            tight: reason == .pressure, lowBattery: reason == .battery, meeting: reason == .meeting,
            opened: reason != .locked)
        defer { setup.fixture.remove() }
        if reason == .dictating { setup.gate.keyDown(UUID()) }
        setup.warmUp.setWindowVisible(true)
        try await waitUntil { setup.clock.sleepers == 1 }
        setup.clock.advance(by: GraphWarmUp.delay)
        try await waitUntil { setup.warmUp.outcome != nil }
        #expect(setup.warmUp.outcome == reason)
        #expect(await setup.reader.hasResidentSnapshot == false)
    }

    /// The person closes the window while the library is being read. The page in flight ends, and no other is read for
    /// a window nobody sees (spec: background reading happens only while the library window is visible).
    @Test(arguments: [false, true]) func hidingTheWindowBetweenTwoPagesEndsTheRead(_ hides: Bool) async throws {
        let asks = Asks()
        // One link more than a page of 64 holds.
        let setup = try await setUp(links: 65, asks: asks)
        defer { setup.fixture.remove() }
        let (warmUp, clock) = (setup.warmUp, setup.clock)
        // The second question comes right before the first page.
        if hides { asks.changed = { if $0 == 2 { warmUp.setWindowVisible(false) } } }
        warmUp.setWindowVisible(true)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: GraphWarmUp.delay)
        try await waitUntil { warmUp.outcome != nil }
        #expect(warmUp.outcome == (hides ? .hidden : .warmed))
        #expect(asks.count == (hides ? 2 : 3))
        #expect(await setup.reader.hasResidentSnapshot == !hides)

        // That was this launch's attempt. Showing the window again starts no other.
        warmUp.setWindowVisible(true)
        #expect(clock.sleepers == 0)
    }

    /// The guard closes between two pages: the unwatched read stops, and nothing is kept from it.
    @Test func aRefusalBeforeAPageDropsTheWork() async throws {
        let setup = try await setUp()
        defer { setup.fixture.remove() }
        let scope = GraphEvidenceScope(notes: .all, meetings: .all)
        await #expect(throws: CancellationError.self) {
            _ = try await setup.reader.warm(scope: scope, time: .during(nil)) { false }
        }
        #expect(await setup.reader.hasResidentSnapshot == false)
        // Graph still opens cold, and its own read waits its turn before the page.
        let snapshot = try await setup.reader.load(scope: scope, time: .during(nil))
        #expect(snapshot.nodes.count == 2)
        #expect(setup.pages.value == 1)
    }

    /// A person opens Graph while the background read runs. The read now belongs to them, so a refusal that would
    /// have stopped it only makes it wait.
    @Test func anOpenGraphAdoptsTheBackgroundRead() async throws {
        let setup = try await setUp()
        defer { setup.fixture.remove() }
        let scope = GraphEvidenceScope(notes: .all, meetings: .all)
        let (asked, ask) = AsyncStream.makeStream(of: Void.self)
        let (joined, join) = AsyncStream.makeStream(of: Void.self)
        let reader = setup.reader
        let warming = Task {
            try await reader.warm(scope: scope, time: .during(nil)) {
                ask.yield()
                for await _ in joined { break }
                return false
            }
        }
        for await _ in asked { break }
        let snapshot = try await reader.load(scope: scope, time: .during(nil), didJoin: { join.yield() })
        #expect(snapshot.nodes.count == 2)
        #expect(try await warming.value)
        #expect(setup.pages.value == 1)
        #expect(await reader.hasResidentSnapshot)
    }

    @Test func aFifthOfTheBatteryIsTheFloor() {
        #expect(GraphWarmUp.isLow(current: 19, full: 100))
        #expect(!GraphWarmUp.isLow(current: 20, full: 100))
        #expect(GraphWarmUp.isLow(current: 999, full: 5_000))
        #expect(!GraphWarmUp.isLow(current: 1_000, full: 5_000))
        #expect(GraphWarmUp.isLow(current: 0, full: 0))
    }
}
