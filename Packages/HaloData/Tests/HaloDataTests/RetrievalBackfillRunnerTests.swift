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
                    try await Task.sleep(for: .seconds(3))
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
