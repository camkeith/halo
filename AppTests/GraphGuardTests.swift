import Foundation
import HaloCore
import HaloData
import HaloModels
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// Graph work yields to dictation (add-graph-view D6, 5.2): it parks at the shared key-down boundary, goes on only after
/// the real release, and a closed or changed library leaves nothing usable behind. `GraphCanvasHostedTests` checks on a
/// real display that no frame is submitted while the guard is held.
@Suite(.timeLimit(.minutes(1))) @MainActor struct GraphGuardTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(notes: .all, meetings: .all)

    /// The language models' own guard, which can be held without a dictation session.
    private final class Resources: LanguageModelInstalls {
        var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
        private(set) var isGuardHeld = false
        private var listeners: [AsyncStream<Bool>.Continuation] = []
        func register(_ specs: [ModelSpec]) {}
        func guardChanges() -> AsyncStream<Bool> {
            let (stream, listener) = AsyncStream.makeStream(of: Bool.self)
            listeners.append(listener)
            return stream
        }
        func hold(_ held: Bool) {
            isGuardHeld = held
            for listener in listeners { listener.yield(held) }
        }
    }

    private final class Counter: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        @discardableResult func add() -> Int {
            count.withLock { count in
                count += 1
                return count
            }
        }
    }

    private func library(notes: Int) async throws -> LibraryTestStore {
        let fixture = try await LibraryTestStore()
        await fixture.store.setNoteIndexer(NoteIndexAdapter())
        for index in 0..<notes {
            let body = index == 0 ? "Outline" : "[[Entry \(index - 1)]] [[Entry 0]]"
            _ = try await fixture.store.createNote(
                title: "Entry \(index)", body: body, at: start.addingTimeInterval(Double(index)))
        }
        return fixture
    }

    /// Waits until a count has stood still for 200 ms, so workers already past their last check have stopped. Work that
    /// goes on fails here.
    private func settledCount(_ count: () -> Int) async throws -> Int {
        var last = count()
        var still = 0
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(20))
            let now = count()
            still = now == last ? still + 1 : 0
            last = now
            if still == 10 { return now }
        }
        Issue.record("The work did not stop")
        return last
    }

    /// A press in the middle of a layout: the solver stops at its next check, stays there through the session and its
    /// one-second hold-over, and then finishes with the same picture an undisturbed solve gives.
    @Test func aLayoutParksAtKeyDownAndFinishesAfterTheRelease() async throws {
        let fixture = try await library(notes: 24)
        defer { fixture.remove() }
        let snapshot = try await GraphStore(store: fixture.store).load(scope: scope, time: .during(nil))
        let undisturbed = try await GraphCanvasScene.build(
            snapshot: snapshot, calendar: .current, presentationID: UUID(), layout: .web)

        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let admission = GraphCanvasAdmission(gate: gate, resources: Resources())
        let session = UUID()
        let checks = Counter()
        let turn = admission.layoutWait
        let solve = Task {
            try await GraphCanvasScene.build(
                snapshot: snapshot, calendar: .current, presentationID: UUID(), layout: .web,
                wait: {
                    if checks.add() == 40 { await gate.keyDown(session) }
                    try await turn()
                })
        }
        try await waitUntil { gate.isHeld }
        let parked = try await settledCount { checks.value }
        gate.settled(session)
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .milliseconds(999))
        try await Task.sleep(for: .milliseconds(50))
        #expect(checks.value == parked)
        clock.advance(by: .milliseconds(1))
        let scene = try await solve.value
        #expect(checks.value > parked)
        #expect(scene.positions == undisturbed.positions)
    }

    /// The resource guard alone also holds the Graph, and a cancelled wait ends instead of staying parked.
    @Test func theResourceGuardHoldsWorkOnItsOwn() async throws {
        let resources = Resources()
        let admission = GraphCanvasAdmission(gate: NotesWorkGate(), resources: resources)
        try await admission.layoutWait()
        resources.hold(true)
        #expect(!admission.allowed)
        let passed = Mutex(false)
        let turn = admission.layoutWait
        let waiting = Task {
            try await turn()
            passed.withLock { $0 = true }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!passed.withLock { $0 })
        resources.hold(false)
        try await waiting.value
        #expect(passed.withLock { $0 } && admission.allowed)

        resources.hold(true)
        let abandoned = Task { try await turn() }
        try await Task.sleep(for: .milliseconds(20))
        abandoned.cancel()
        await #expect(throws: CancellationError.self) { try await abandoned.value }
        #expect(!admission.allowed)
    }

    /// A press and a release ask nothing of the graph: no page, no build, no poll.
    @Test func dictationNeverReadsTheGraph() async throws {
        let fixture = try await library(notes: 3)
        defer { fixture.remove() }
        let pages = Counter()
        let reader = GraphStore(store: fixture.store, wait: { pages.add() })
        let clock = TestClock()
        let gate = NotesWorkGate(clock: clock)
        let model = GraphSectionModel(
            store: fixture.store, reader: reader, admission: GraphCanvasAdmission(gate: gate, resources: Resources()))
        let request = GraphSectionModel.Request(
            query: "", tagPaths: [], includeNotes: true, includeMeetings: false, ownerIdentities: false,
            calendar: .current, time: .during(nil))
        let reading = Task { await model.observe(request) }
        defer {
            reading.cancel()
            model.clear()
        }
        try await waitUntil { if case .ready = model.phase(for: request) { true } else { false } }
        let before = pages.value
        for _ in 0..<3 {
            let session = UUID()
            gate.keyDown(session)
            #expect(gate.isHeld)
            gate.settled(session)
            try await waitUntil { clock.sleepers == 1 }
            clock.advance(by: .seconds(1))
            try await waitUntil { !gate.isHeld }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(pages.value == before)
    }

    /// Lock and a changed library fail closed: a read in flight publishes nothing, and none of it is kept.
    @Test(arguments: [true, false]) func aReadThatOutlivesItsLibraryIsDropped(closes: Bool) async throws {
        let fixture = try await library(notes: 3)
        defer { fixture.remove() }
        let store = fixture.store
        let (arrived, arrive) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let reader = GraphStore(store: store)
        let scope = scope
        let read = Task {
            try await reader.load(scope: scope, time: .during(nil)) {
                arrive.yield()
                for await _ in released { break }
            }
        }
        for await _ in arrived { break }
        if closes {
            await store.close()
        } else {
            _ = try await store.createNote(title: "Later", body: "[[Entry 0]]", at: start.addingTimeInterval(60))
        }
        release.yield()
        await #expect(throws: (any Error).self) { _ = try await read.value }
        #expect(await reader.hasResidentSnapshot == false)
    }

    #if DEBUG
        /// The `make g0` load is the same work behind the same gate: it makes progress, parks on a press, stays parked
        /// until the hold-over ends and then goes on.
        @Test func theLayoutLoadParksAndResumesWithTheRunsDictations() async throws {
            let clock = TestClock()
            let gate = NotesWorkGate(clock: clock)
            let load = GraphLayoutLoad(
                gate: gate, root: FileManager.default.temporaryDirectory.appending(path: "GraphGuard-\(UUID())"),
                noteCount: 12)
            await load.start()
            try await waitUntil { load.cycles > 0 }
            #expect(!load.steps().isEmpty && load.steps().allSatisfy { $0 >= 0 })
            #expect(load.parked == 0)

            let session = UUID()
            gate.keyDown(session)
            try await waitUntil { load.parked > 0 }
            _ = try await settledCount { load.steps().count }
            let cycles = load.cycles
            gate.settled(session)
            try await waitUntil { clock.sleepers == 1 }
            clock.advance(by: .seconds(1))
            try await waitUntil { load.cycles > cycles + 1 }

            // Nothing runs after stop, so the idle trial that follows is idle.
            await load.stop()
            _ = try await settledCount { load.steps().count }
            await load.close()
        }
    #endif
}
