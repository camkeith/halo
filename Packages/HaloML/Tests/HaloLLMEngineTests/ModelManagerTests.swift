import HaloLLMEngine
import Synchronization
import Testing

/// Blocks callers of `wait()` until `open()`.
private final class Gate: Sendable {
    private let state = Mutex<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

private func eventually(_ condition: @Sendable () async -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("condition never became true")
}

@Suite(.timeLimit(.minutes(1))) struct ModelManagerTests {
    @Test func interactiveRunsBeforeQueuedBackground() async throws {
        let manager = ModelManager()
        let gate = Gate()
        let order = Mutex<[String]>([])

        let firstJob: @Sendable () async throws -> Void = {
            order.withLock { $0.append("bg start") }
            await gate.wait()
            order.withLock { $0.append("bg end") }
        }
        let interactiveJob: @Sendable () async throws -> Void = {
            order.withLock { $0.append("interactive") }
        }
        let secondBackgroundJob: @Sendable () async throws -> Void = {
            order.withLock { $0.append("bg2") }
        }

        let first = Task { try await manager.submit(.background, firstJob) }
        await eventually { order.withLock { $0 } == ["bg start"] }

        let interactive = Task { try await manager.submit(.interactive, interactiveJob) }
        let secondBackground = Task { try await manager.submit(.background, secondBackgroundJob) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(order.withLock { $0 } == ["bg start"])

        gate.open()
        try await first.value
        try await interactive.value
        try await secondBackground.value
        #expect(order.withLock { $0 } == ["bg start", "bg end", "interactive", "bg2"])
    }

    @Test func twoJobsNeverOverlap() async throws {
        let manager = ModelManager()
        let state = Mutex((active: 0, maxActive: 0))
        let gate = Gate()

        let aJob: @Sendable () async throws -> Void = {
            state.withLock {
                $0.active += 1
                $0.maxActive = max($0.maxActive, $0.active)
            }
            await gate.wait()
            state.withLock { $0.active -= 1 }
        }
        let bJob: @Sendable () async throws -> Void = {
            state.withLock {
                $0.active += 1
                $0.maxActive = max($0.maxActive, $0.active)
            }
            state.withLock { $0.active -= 1 }
        }

        let a = Task { try await manager.submit(.interactive, aJob) }
        await eventually { state.withLock { $0.active } == 1 }
        let b = Task { try await manager.submit(.interactive, bJob) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.withLock { $0.maxActive } == 1)
        gate.open()
        try await a.value
        try await b.value
        #expect(state.withLock { $0.maxActive } == 1)
    }
}
