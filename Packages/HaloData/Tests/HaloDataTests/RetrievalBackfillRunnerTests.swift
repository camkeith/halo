import Foundation
import Synchronization
import Testing

@testable import HaloData

@MainActor @Suite struct RetrievalBackfillRunnerTests {
    /// At background priority macOS holds the search model's process back so far that a batch took seconds.
    @Test(arguments: [TaskPriority.background, .utility]) func stepsRunAtThePriorityOfTheirOwner(
        priority: TaskPriority
    ) async {
        let seen = Mutex<TaskPriority?>(nil)
        let runner = RetrievalBackfillRunner(
            mayRun: { true }, shouldPause: { false },
            advance: { _ in
                seen.withLock { $0 = Task.basePriority }
                return .idle
            },
            sleep: { _ in throw CancellationError() }, onError: { _ in })
        await Task(priority: priority) { await runner.run() }.value
        #expect(seen.withLock { $0 } == priority)
    }

    /// The word index writes to the library, and a save must not wait behind a write that macOS holds back.
    @Test(
        arguments: [(.background, .utility), (.utility, .utility), (.userInitiated, .userInitiated)]
            as [(TaskPriority, TaskPriority)])
    func theWordIndexIsNeverWrittenAtBackgroundPriority(owner: TaskPriority, step: TaskPriority) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let seen = Mutex<[TaskPriority]>([])
        let asked = AsyncStream<Void>.makeStream()
        let runner = RetrievalBackfillRunner(
            store: store, mayRun: { true },
            shouldPause: {
                // Asked once by the runner itself, then inside the step.
                if !Thread.isMainThread, let priority = Task.basePriority {
                    seen.withLock { $0.append(priority) }
                    asked.continuation.yield(())
                }
                return false
            }, onError: { _ in Issue.record("Projection failed") })
        let task = Task(priority: owner) { await runner.run() }
        var first = asked.stream.makeAsyncIterator()
        _ = await first.next()
        task.cancel()
        await task.value
        #expect(seen.withLock { $0 }.allSatisfy { $0 == step })
        await store.close()
    }

    @Test func cancellingTheOwnerCancelsTheRaisedStep() async {
        let started = AsyncStream<Void>.makeStream()
        let task = Task(priority: .background) {
            try await RetrievalBackfillRunner.notInBackground {
                started.continuation.yield(())
                // Longer than any run, so only the cancellation can end it.
                try await Task.sleep(for: .seconds(86_400))
            }
        }
        var start = started.stream.makeAsyncIterator()
        _ = await start.next()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// Only the owner's own wait raises the graph's name reading; the search model's priority does not.
    @Test(arguments: [false, true]) func namesAreReadAtBackgroundPriorityUnlessTheOwnerWaits(waiting: Bool) async {
        let seen = Mutex<TaskPriority?>(nil)
        let step: @Sendable (@escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep = { _ in
            seen.withLock { $0 = Task.basePriority }
            return .idle
        }
        let runner = RetrievalBackfillRunner(
            mayRun: { true }, shouldPause: { false }, mayRunForOwner: { true }, advanceGraph: step, advance: step,
            sleep: { _ in throw CancellationError() }, onError: { _ in })
        if waiting { runner.ownerIsWaiting(steps: 1) }
        await Task(priority: .background) { await runner.run() }.value
        #expect(seen.withLock { $0 } == (waiting ? .utility : .background))
    }

    @Test func waitsForPowerAndDictationAndRechecksAdmissionInsideEachStep() async {
        var powerReady = false
        let guardHeld = Mutex(true)
        let steps = Mutex(0)
        var sleeps: [Duration] = []
        let runner = RetrievalBackfillRunner(
            mayRun: { powerReady }, shouldPause: { guardHeld.withLock { $0 } },
            advance: { admission in
                #expect(admission())
                let step = steps.withLock { value in
                    value += 1
                    return value
                }
                if step == 1 {
                    guardHeld.withLock { $0 = true }
                    #expect(!admission())
                    return .parked
                }
                return .idle
            },
            sleep: { delay in
                sleeps.append(delay)
                if sleeps.count == 1 {
                    powerReady = true
                } else if delay != .seconds(30) {
                    guardHeld.withLock { $0 = false }
                } else {
                    throw CancellationError()
                }
            },
            onError: { _ in Issue.record("Projection failed") })
        await runner.run()
        #expect(sleeps == [.seconds(10), .seconds(10), .seconds(2), .seconds(30)])
        #expect(steps.withLock { $0 } == 2)
    }

    @Test func startingCaptureCancelsInFlightStepAndRetriesAfterCapture() async {
        var capturing = false
        var sleeps: [Duration] = []
        let calls = Mutex(0)
        let started = AsyncStream<Void>.makeStream()
        let runner = RetrievalBackfillRunner(
            mayRun: { !capturing }, shouldPause: { false },
            advance: { admission in
                let call = calls.withLock { value in
                    value += 1
                    return value
                }
                guard call == 1 else { return .idle }
                started.continuation.yield(())
                do {
                    try await Task.sleep(for: waitLimit(.seconds(3)))
                    Issue.record("Meeting capture did not cancel the step")
                    return .idle
                } catch {
                    #expect(!admission())
                    #expect(await Task.detached { !admission() }.value)
                    throw error
                }
            },
            sleep: { delay in
                sleeps.append(delay)
                if delay == .seconds(10) { capturing = false }
                if delay == .seconds(30) { throw CancellationError() }
            },
            onError: { _ in Issue.record("Projection failed") })
        let task = Task { await runner.run() }
        var start = started.stream.makeAsyncIterator()
        _ = await start.next()
        capturing = true
        runner.captureWillStart()
        await task.value
        #expect(sleeps == [.seconds(2), .seconds(10), .seconds(30)])
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func aWaitingOwnerWakesTheRunnerForNamesOnlyAndNeverDuringARecording() async {
        var recording = true
        var sleeps: [Duration] = []
        @MainActor final class Box { var runner: RetrievalBackfillRunner? }
        let box = Box()
        let background = Mutex(0)
        let names = Mutex(0)
        let runner = RetrievalBackfillRunner(
            mayRun: { false }, shouldPause: { false }, mayRunForOwner: { !recording },
            advanceGraph: { _ in
                names.withLock { $0 += 1 }
                return .projected
            },
            advance: { _ in
                background.withLock { $0 += 1 }
                return .idle
            },
            sleep: { delay in
                sleeps.append(delay)
                switch sleeps.count {
                case 1:
                    // A page opens while a meeting records: the request wakes the runner, which still waits.
                    box.runner?.ownerIsWaiting(steps: 2)
                    try Task.checkCancellation()
                    Issue.record("The request did not wake the runner")
                case 2:
                    #expect(names.withLock { $0 } == 0)
                    recording = false
                case 5: throw CancellationError()
                default: break
                }
            },
            onError: { _ in Issue.record("Projection failed") })
        box.runner = runner
        await runner.run()
        #expect(
            sleeps == [.seconds(10), .seconds(10), .milliseconds(100), .milliseconds(100), .seconds(10)])
        #expect(names.withLock { $0 } == 2)
        #expect(background.withLock { $0 } == 0)
    }

    @Test func aClosedStoreStopsTheRunner() async {
        let runner = RetrievalBackfillRunner(
            mayRun: { true }, shouldPause: { false },
            advance: { _ in throw StoreError.notOpen },
            sleep: { _ in
                Issue.record("Closed library retried")
                throw CancellationError()
            },
            onError: { _ in Issue.record("Close is not a projection failure") })
        await runner.run()
    }
}
