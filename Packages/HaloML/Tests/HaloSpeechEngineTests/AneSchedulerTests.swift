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

    // MARK: Meeting classes (add-meeting-capture D8)

    /// The order jobs ran in.
    final class Order: Sendable {
        private let items = Mutex<[String]>([])

        func append(_ name: String) { items.withLock { $0.append(name) } }
        var all: [String] { items.withLock { $0 } }
    }

    /// Runs a job that appends `name` to `order` and returns when it has.
    static func job(_ name: String, _ order: Order) -> @Sendable () async throws -> Void {
        { order.append(name) }
    }

    /// Starts a blocking job on `scheduler` and returns once it runs.
    static func blocker(_ scheduler: AneScheduler, _ gate: Gate, _ order: Order) async -> Task<Void, any Error> {
        let task = Task {
            try await scheduler.run(.dictationFinal, engine: .ultra) {
                order.append("running")
                await gate.wait()
            }
        }
        await eventually("blocker started") { order.all == ["running"] }
        return task
    }

    @Test func dictationFinalJumpsAQueuedMeetingWindow() async throws {
        let scheduler = AneScheduler()
        let (gate, order) = (Gate(), Order())
        let blocker = await Self.blocker(scheduler, gate, order)
        let live = Task { try await scheduler.run(.meetingLive, engine: .ultra, Self.job("live", order)) }
        try await Task.sleep(for: .milliseconds(50))
        let final = Task { try await scheduler.run(.dictationFinal, engine: .ultra, Self.job("final", order)) }
        try await Task.sleep(for: .milliseconds(50))
        gate.open()
        try await blocker.value
        try await live.value
        try await final.value
        #expect(order.all == ["running", "final", "live"])
    }

    @Test func meetingWindowRunsBeforeAlwaysOnLiveAndHistory() async throws {
        let scheduler = AneScheduler()
        let (gate, order) = (Gate(), Order())
        let blocker = await Self.blocker(scheduler, gate, order)
        let alwaysOn = Task { try await scheduler.run(.alwaysOnLive, engine: .ultra, Self.job("alwaysOn", order)) }
        try await Task.sleep(for: .milliseconds(50))
        let history = Task { try await scheduler.run(.historyPass, engine: .ultra, Self.job("history", order)) }
        try await Task.sleep(for: .milliseconds(50))
        let live = Task { try await scheduler.run(.meetingLive, engine: .ultra, Self.job("live", order)) }
        try await Task.sleep(for: .milliseconds(50))
        gate.open()
        for task in [blocker, alwaysOn, history, live] { try await task.value }
        #expect(order.all == ["running", "live", "alwaysOn", "history"])
    }

    @Test func repassAndAlwaysOnPostShareOneClassInArrivalOrder() async throws {
        let scheduler = AneScheduler()
        let (gate, order) = (Gate(), Order())
        let blocker = await Self.blocker(scheduler, gate, order)
        let post = Task { try await scheduler.run(.alwaysOnPost, engine: .ultra, Self.job("post", order)) }
        try await Task.sleep(for: .milliseconds(50))
        let repass = Task { try await scheduler.run(.meetingRepass, engine: .ultra, Self.job("repass", order)) }
        try await Task.sleep(for: .milliseconds(50))
        let history = Task { try await scheduler.run(.historyPass, engine: .ultra, Self.job("history", order)) }
        try await Task.sleep(for: .milliseconds(50))
        gate.open()
        for task in [blocker, post, repass, history] { try await task.value }
        #expect(order.all == ["running", "history", "post", "repass"])
    }

    @Test func repassWaitsForALiveMeeting() async throws {
        let open = Mutex(true)
        let scheduler = AneScheduler(postJobsBlocked: { open.withLock { $0 } })
        let order = Order()
        let repass = Task { try await scheduler.run(.meetingRepass, engine: .ultra, Self.job("repass", order)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(order.all.isEmpty)
        // A live window still runs while the repass waits.
        try await scheduler.run(.meetingLive, engine: .ultra, Self.job("live", order))
        try await Task.sleep(for: .milliseconds(50))
        #expect(order.all == ["live"])
        open.withLock { $0 = false }
        await scheduler.dispatchIfIdle()
        try await repass.value
        #expect(order.all == ["live", "repass"])
    }

    @Test func repassWaitsForADictationThatOpensBetweenBlocks() async throws {
        let open = Mutex(false)
        let scheduler = AneScheduler(postJobsBlocked: { open.withLock { $0 } })
        let order = Order()
        let firstGate = Gate()
        let first = Task {
            try await scheduler.run(.meetingRepass, engine: .ultra) {
                order.append("block 1")
                await firstGate.wait()
            }
        }
        await eventually("first block started") { order.all == ["block 1"] }
        let second = Task { try await scheduler.run(.meetingRepass, engine: .ultra, Self.job("block 2", order)) }
        try await Task.sleep(for: .milliseconds(50))
        open.withLock { $0 = true }
        firstGate.open()
        try await first.value
        try await Task.sleep(for: .milliseconds(100))
        #expect(order.all == ["block 1"])
        try await scheduler.run(.dictationFinal, engine: .ultra, Self.job("final", order))
        open.withLock { $0 = false }
        await scheduler.dispatchIfIdle()
        try await second.value
        #expect(order.all == ["block 1", "final", "block 2"])
    }

    @Test func meetingClassesRunAtTheirPriorities() async throws {
        let scheduler = AneScheduler()
        let live = Mutex<TaskPriority?>(nil)
        let repass = Mutex<TaskPriority?>(nil)
        // Each job reads its base priority, which a waiter's escalation never changes, so a `.low` caller still
        // tells `.utility` from `.background`. A `.background` caller is not used: under heavy load macOS may not
        // schedule it within `eventually`'s 5 s.
        let liveRun = Task.detached(priority: .low) {
            let observed = try await scheduler.run(.meetingLive, engine: .ultra) { Task.basePriority }
            live.withLock { $0 = observed }
        }
        let repassRun = Task.detached(priority: .low) {
            let observed = try await scheduler.run(.meetingRepass, engine: .ultra) { Task.basePriority }
            repass.withLock { $0 = observed }
        }
        await eventually("both ran") { live.withLock { $0 } != nil && repass.withLock { $0 } != nil }
        try await liveRun.value
        try await repassRun.value
        #expect(live.withLock { $0 } == .utility)
        #expect(repass.withLock { $0 } == .utility)
    }

    @Test func jobsSeeTheirSlotKind() async throws {
        let scheduler = AneScheduler()
        #expect(AneScheduler.currentJob == nil)
        let kind = try await scheduler.run(.meetingLive, engine: .ultra) { AneScheduler.currentJob }
        #expect(kind == .meetingLive)
    }
}
