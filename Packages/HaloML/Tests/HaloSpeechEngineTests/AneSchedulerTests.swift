import HaloCore
import Synchronization
import Testing

@testable import HaloSpeechEngine

@Suite(.timeLimit(.minutes(1))) struct AneSchedulerTests {
    /// Counts jobs that started and the most that ever ran at once.
    final class Overlap: Sendable {
        let state = Mutex((active: 0, maxActive: 0, started: 0))

        func job(_ gate: Gate) -> @Sendable () async throws -> Void {
            {
                self.state.withLock {
                    $0.active += 1
                    $0.started += 1
                    $0.maxActive = max($0.maxActive, $0.active)
                }
                await gate.wait()
                self.state.withLock { $0.active -= 1 }
            }
        }

        var started: Int { state.withLock { $0.started } }
    }

    @Test func twoFinalsNeverOverlap() async throws {
        let scheduler = AneScheduler()
        let overlap = Overlap()
        let (first, second) = (Gate(), Gate())
        let a = Task { try await scheduler.run(.dictationFinal, engine: .ultra, overlap.job(first)) }
        await eventually("first final started") { overlap.started == 1 }
        let b = Task { try await scheduler.run(.dictationFinal, engine: .ultra, overlap.job(second)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(overlap.started == 1)
        first.open()
        await eventually("second final started") { overlap.started == 2 }
        second.open()
        try await a.value
        try await b.value
        #expect(overlap.state.withLock { $0.maxActive } == 1)
    }

    @Test func jobsRunAtThePriorityOfTheirKind() async throws {
        let scheduler = AneScheduler()
        // Submitted from a low-priority task, as a low-QoS XPC call or CI's test runner would: the final still runs
        // at .userInitiated.
        let finalPriority = try await atLowPriority {
            try await scheduler.run(.dictationFinal, engine: .ultra) { Task.currentPriority }
        }
        #expect(finalPriority >= .userInitiated)

        let backgroundPriority = Mutex<TaskPriority?>(nil)
        let submitted = await scheduler.submitBackground(engine: .parakeetV2) {
            backgroundPriority.withLock { $0 = Task.currentPriority }
        }
        #expect(submitted)
        await eventually("background job ran") { backgroundPriority.withLock { $0 } != nil }
        #expect(backgroundPriority.withLock { $0 } == .utility)
    }

    @Test func finalRunsNextAndSecondBackgroundIsDropped() async throws {
        let scheduler = AneScheduler()
        let gate = Gate()
        let order = Mutex<[String]>([])
        let first = await scheduler.submitBackground(engine: .ultra) {
            order.withLock { $0.append("background start") }
            await gate.wait()
            order.withLock { $0.append("background end") }
        }
        #expect(first)
        await eventually("background started") { order.withLock { $0 } == ["background start"] }

        let final = Task {
            try await scheduler.run(.dictationFinal, engine: .ultra) { order.withLock { $0.append("final") } }
        }
        let second = await scheduler.submitBackground(engine: .parakeetV2) {
            order.withLock { $0.append("second background") }
        }
        #expect(!second)

        gate.open()
        try await final.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(order.withLock { $0 } == ["background start", "background end", "final"])
    }

    @Test func backgroundInsideTheResidencyWindowIsDropped() async throws {
        let clock = ManualClock()
        let scheduler = AneScheduler(clock: clock.read)
        try await scheduler.run(.dictationFinal, engine: .ultra) {}

        clock.advance(by: .seconds(1))
        let early = await scheduler.submitBackground(engine: .ultra) {}
        #expect(!early)

        clock.advance(by: .seconds(1))
        let ran = Mutex(false)
        let late = await scheduler.submitBackground(engine: .ultra) { ran.withLock { $0 = true } }
        #expect(late)
        await eventually("background job ran") { ran.withLock { $0 } }
    }

    @Test func finalRecordsLastUse() async throws {
        let clock = ManualClock()
        let scheduler = AneScheduler(clock: clock.read)
        #expect(await scheduler.lastUse(of: .ultra) == nil)

        try await scheduler.run(.dictationFinal, engine: .ultra) {}
        #expect(await scheduler.lastUse(of: .ultra) == clock.now)

        clock.advance(by: .seconds(30))
        try await scheduler.run(.dictationFinal, engine: .ultra) {}
        #expect(await scheduler.lastUse(of: .ultra) == clock.now)
        #expect(await scheduler.lastUse(of: .parakeetV2) == nil)
    }

    @Test func alwaysOnLiveWaitsBehindFinalAndRunsBeforePost() async throws {
        // Medium floor: the post job's .background QoS can starve under load; this test checks order, not priority.
        try await AneScheduler.$minimumJobPriority.withValue(.medium) {
            let scheduler = AneScheduler()
            let gate = Gate()
            let order = Mutex<[String]>([])
            let postPriority = Mutex<TaskPriority?>(nil)
            let finalJob: @Sendable () async throws -> Void = {
                order.withLock { $0.append("final start") }
                await gate.wait()
                order.withLock { $0.append("final end") }
            }
            let liveJob: @Sendable () async throws -> Void = {
                order.withLock { $0.append("live") }
            }
            let postJob: @Sendable () async throws -> Void = {
                postPriority.withLock { $0 = Task.currentPriority }
                order.withLock { $0.append("post") }
            }

            let final = Task { try await scheduler.run(.dictationFinal, engine: .ultra, finalJob) }
            await eventually("final started") { order.withLock { $0 } == ["final start"] }

            let live = Task { try await scheduler.run(.alwaysOnLive, engine: .ultra, liveJob) }
            await eventually("live queued") { await scheduler.queuedKinds == [.alwaysOnLive] }
            let post = Task { try await scheduler.run(.alwaysOnPost, engine: .ultra, postJob) }
            await eventually("post queued") { await scheduler.queuedKinds == [.alwaysOnLive, .alwaysOnPost] }
            #expect(order.withLock { $0 } == ["final start"])

            gate.open()
            try await final.value
            try await live.value
            try await post.value
            #expect(order.withLock { $0 } == ["final start", "final end", "live", "post"])
            #expect(try #require(postPriority.withLock { $0 }) >= .medium)
        }
    }

    @Test func alwaysOnLiveRunsAtUtility() async throws {
        let scheduler = AneScheduler()
        let priority = try await atLowPriority {
            try await scheduler.run(.alwaysOnLive, engine: .ultra) { Task.currentPriority }
        }
        #expect(priority == .utility)
    }

    @Test func historyPassRunsAfterALaterFinalAndBeforePost() async throws {
        // Medium floor: the post job's .background QoS can starve under load; this test checks order, not priority.
        try await AneScheduler.$minimumJobPriority.withValue(.medium) {
            let scheduler = AneScheduler()
            let gate = Gate()
            let order = Mutex<[String]>([])
            let postPriority = Mutex<TaskPriority?>(nil)
            let blockerJob: @Sendable () async throws -> Void = {
                order.withLock { $0.append("running") }
                await gate.wait()
            }
            let postJob: @Sendable () async throws -> Void = {
                postPriority.withLock { $0 = Task.currentPriority }
                order.withLock { $0.append("post") }
            }
            let historyJob: @Sendable () async throws -> Void = { order.withLock { $0.append("history") } }
            let finalJob: @Sendable () async throws -> Void = { order.withLock { $0.append("final") } }

            let blocker = Task { try await scheduler.run(.alwaysOnLive, engine: .ultra, blockerJob) }
            await eventually("blocker started") { order.withLock { $0 } == ["running"] }
            let post = Task { try await scheduler.run(.alwaysOnPost, engine: .ultra, postJob) }
            await eventually("post queued") { await scheduler.queuedKinds == [.alwaysOnPost] }
            let history = Task { try await scheduler.run(.historyPass, engine: .ultra, historyJob) }
            await eventually("history queued") { await scheduler.queuedKinds == [.alwaysOnPost, .historyPass] }
            let final = Task { try await scheduler.run(.dictationFinal, engine: .ultra, finalJob) }
            await eventually("final queued") {
                await scheduler.queuedKinds == [.alwaysOnPost, .historyPass, .dictationFinal]
            }
            #expect(order.withLock { $0 } == ["running"])

            gate.open()
            try await blocker.value
            try await final.value
            try await history.value
            try await post.value
            #expect(order.withLock { $0 } == ["running", "final", "history", "post"])
            #expect(try #require(postPriority.withLock { $0 }) >= .medium)
        }
    }

    @Test func minimumJobPriorityRaisesOnlyInsideItsBinding() {
        #expect(AneScheduler.jobPriority(for: .alwaysOnPost) == .background)
        #expect(AneScheduler.jobPriority(for: .dictationFinal) == .userInitiated)
        AneScheduler.$minimumJobPriority.withValue(.medium) {
            #expect(AneScheduler.jobPriority(for: .alwaysOnPost) == .medium)
            #expect(AneScheduler.jobPriority(for: .dictationFinal) == .userInitiated)
        }
    }

    /// A model self-test runs its jobs as `.historyPass` (add-model-self-test D5), so a dictation final never waits
    /// behind more than the self-test job already running.
    @Test("dictation final runs before the next selfTest job")
    func dictationFinalRunsBeforeTheNextSelfTestJob() async throws {
        let scheduler = AneScheduler()
        let gate = Gate()
        let order = Mutex<[String]>([])
        let runningJob: @Sendable () async throws -> Void = {
            order.withLock { $0.append("selfTest 1") }
            await gate.wait()
        }
        let nextJob: @Sendable () async throws -> Void = { order.withLock { $0.append("selfTest 2") } }
        let finalJob: @Sendable () async throws -> Void = { order.withLock { $0.append("final") } }

        let running = Task { try await scheduler.run(.historyPass, engine: .ultra, runningJob) }
        await eventually("selfTest job started") { order.withLock { $0 } == ["selfTest 1"] }
        let next = Task { try await scheduler.run(.historyPass, engine: .ultra, nextJob) }
        try await Task.sleep(for: .milliseconds(50))
        let final = Task { try await scheduler.run(.dictationFinal, engine: .ultra, finalJob) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(order.withLock { $0 } == ["selfTest 1"])

        gate.open()
        try await running.value
        try await final.value
        try await next.value
        #expect(order.withLock { $0 } == ["selfTest 1", "final", "selfTest 2"])
    }

    @Test func historyPassIsQueuedNotDroppedWhileAJobRuns() async throws {
        let scheduler = AneScheduler()
        let gate = Gate()
        let started = Mutex(false)
        let ran = Mutex(false)
        let blockerJob: @Sendable () async throws -> Void = {
            started.withLock { $0 = true }
            await gate.wait()
        }
        let historyJob: @Sendable () async throws -> Void = { ran.withLock { $0 = true } }

        let blocker = Task { try await scheduler.run(.dictationFinal, engine: .ultra, blockerJob) }
        await eventually("blocker started") { started.withLock { $0 } }
        let history = Task { try await scheduler.run(.historyPass, engine: .ultra, historyJob) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!ran.withLock { $0 })

        gate.open()
        try await blocker.value
        try await history.value
        #expect(ran.withLock { $0 })
    }

    @Test func historyPassRunsAtUtility() async throws {
        let scheduler = AneScheduler()
        let priority = try await atLowPriority {
            try await scheduler.run(.historyPass, engine: .ultra) { Task.currentPriority }
        }
        #expect(priority == .utility)
    }
}
