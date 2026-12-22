import Foundation
import HaloCore
import Testing

@testable import HaloLLMEngine

/// The shedding ladder with injected events, clock and exit (add-llm-service D10, task 6.5).
@Suite(.timeLimit(.minutes(1))) struct MemoryPressureTests {
    @Test func warningPausesBackgroundUntilTenSecondsOfNormal() async throws {
        let clock = ManualClock()
        let h = try await Harness(clock: clock)
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        await h.manager.handlePressure(.warning)
        #expect(await h.manager.status().pressure == .warning)
        let runners = h.log.runnerCount
        let manager = h.manager
        let notes = Task {
            try await manager.generate(LLMRequest(role: .notes, messages: userMessage("summary"), maxTokens: 4))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.log.runnerCount == runners)

        await h.manager.handlePressure(.normal)
        await eventually { clock.sleeperCount >= 1 }
        clock.advance(by: .seconds(9))
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.log.runnerCount == runners)
        #expect(await h.manager.status().pressure == .warning)

        clock.advance(by: .seconds(1))
        #expect(try await notes.value.text == "OK")
        #expect(await h.manager.status().pressure == .normal)
    }

    @Test func interactiveWorkRunsDuringAWarning() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        await h.manager.handlePressure(.warning)
        let result = try await h.manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        #expect(result.text == "OK")
    }

    @Test func criticalCancelsInFlightWorkBeforeExiting() async throws {
        let order = Recorder<String>()
        let h = try await Harness(onExit: { order.append("exit") })
        h.loader.reply.withLock { $0 = Array(repeating: 120, count: 1_000) }
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        h.log.stepSeconds.withLock { $0 = 0.005 }
        let manager = h.manager
        let running = Task {
            let result = try await manager.generate(
                LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 1_000))
            order.append("reply \(result.finish.rawValue)")
        }
        try await Task.sleep(for: .milliseconds(50))
        await h.manager.handlePressure(.critical)
        try await running.value
        #expect(order.all == ["reply cancelled", "exit"])
        #expect(h.exits.all == [0])
        #expect(await h.residency().isEmpty)
        #expect(h.transaction.events.all.last == "end")
        #expect(h.defaults.string(forKey: ModelManager.lastExitKey) == LLMLastExit.memoryPressure.rawValue)

        // The relaunched service reports why the last one ended.
        let relaunched = ModelManager(
            environment: ModelManager.Environment(
                loader: h.loader, verifier: ServiceVerifier(hash: { _, _, _ in }), memory: h.memory,
                transaction: FakeTransaction(), gate: GPUGate(watchdogInterval: nil),
                machine: MachineInfo(chip: "Test", memoryGB: 48), defaults: ServiceDefaults(h.defaults)))
        #expect(await relaunched.status().lastExit == .memoryPressure)
    }

    @Test func criticalExitsWhenTheTokenStaysBusy() async throws {
        // A holder that cannot stop at a step boundary, as a load reading weights or parked on the guard.
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let latch = Gate()
        let started = Recorder<Bool>()
        let manager = h.manager
        let busy = Task {
            try await manager.submit(.interactive) {
                started.append(true)
                await latch.wait()
            }
        }
        await eventually { !started.all.isEmpty }
        await h.manager.handlePressure(.critical)
        #expect(h.exits.all == [0])
        #expect(h.transaction.events.all.last == "end")
        #expect(h.defaults.string(forKey: ModelManager.lastExitKey) == LLMLastExit.memoryPressure.rawValue)
        latch.open()
        try await busy.value
    }

    @Test func theProductionMaskIncludesNormal() {
        #expect(MemoryPressureMonitor.productionMask.contains(.normal))
        #expect(MemoryPressureMonitor.productionMask.contains(.warning))
        #expect(MemoryPressureMonitor.productionMask.contains(.critical))
        #expect(MemoryPressureMonitor.level([.critical]) == .critical)
        #expect(MemoryPressureMonitor.level([.warning]) == .warning)
        #expect(MemoryPressureMonitor.level([.normal]) == .normal)
    }
}

/// MLX's limits by memory size (D10).
@Suite struct MemoryPolicyTests {
    @Test func cacheLimitFollowsMemory() {
        let gibibyte = HardwareModelTiers.gibibyte
        #expect(MemoryPolicy.cacheLimit(memoryBytes: 16 * gibibyte) == 256 << 20)
        #expect(MemoryPolicy.cacheLimit(memoryBytes: 24 * gibibyte) == 256 << 20)
        #expect(MemoryPolicy.cacheLimit(memoryBytes: 32 * gibibyte) == 512 << 20)
        #expect(MemoryPolicy.cacheLimit(memoryBytes: 48 * gibibyte) == 1 << 30)
        #expect(MemoryPolicy.cacheLimit(memoryBytes: 64 * gibibyte) == 1 << 30)
    }

    @Test func commandBuffersAreShortOnlyOnSmallMacs() {
        let gibibyte = HardwareModelTiers.gibibyte
        #expect(MemoryPolicy.operationsPerBuffer(memoryBytes: 8 * gibibyte) == 10)
        #expect(MemoryPolicy.operationsPerBuffer(memoryBytes: 16 * gibibyte) == 10)
        #expect(MemoryPolicy.operationsPerBuffer(memoryBytes: 24 * gibibyte - 1) == 10)
        #expect(MemoryPolicy.operationsPerBuffer(memoryBytes: 24 * gibibyte) == nil)
        #expect(MemoryPolicy.operationsPerBuffer(memoryBytes: 32 * gibibyte) == nil)
        #expect(MemoryPolicy.operationsPerBuffer(memoryBytes: 64 * gibibyte) == nil)
    }

    /// MLX reads `MLX_MAX_OPS_PER_BUFFER` on its first GPU operation and keeps that value for the process, so
    /// `apply` must set it before any MLX call and the service must call `apply` first (speed-up-answers 3.2).
    @Test func theServiceSetsTheBufferLengthBeforeMLXStarts() throws {
        let root = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let policy = try String(
            contentsOf: root.appending(path: "Packages/HaloML/Sources/HaloLLMEngine/MemoryPolicy.swift"),
            encoding: .utf8)
        let body = try #require(policy.range(of: "public static func apply(memoryBytes: UInt64) {"))
        let lines = policy[body.upperBound...].split(separator: "\n", omittingEmptySubsequences: false)
        let variable = try #require(lines.firstIndex { $0.contains("MLX_MAX_OPS_PER_BUFFER") })
        let limit = try #require(lines.firstIndex { $0.contains("Memory.cacheLimit") })
        #expect(variable < limit)

        let main = try String(contentsOf: root.appending(path: "Services/HaloLLM/main.swift"), encoding: .utf8)
        let statements = main.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let applies = try #require(statements.firstIndex { $0.contains("MemoryPolicy.apply(") })
        // The gate runner, the bench and the model manager are what can start MLX there.
        let starts = try #require(statements.firstIndex { $0.contains("GateRunner") || $0.contains("ModelManager") })
        #expect(applies < starts)
    }

    @Test func theWiredLimitIsZero() {
        #expect(MemoryPolicy.wiredLimitBytes == 0)
        #expect(MemoryPolicy.clearCacheAbovePromptTokens == 8_000)
    }
}
