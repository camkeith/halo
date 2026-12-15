import Foundation
import HaloCore
import Testing

@testable import HaloLLMEngine

/// Ask's opt-in real-model figures (add-ask task 13.6, report 14 §8.6): the first token of a one-step answer, a
/// follow-up's first token on a six-turn chat with full prefill (the baseline for the D6 follow-up, K2), and two
/// streams sharing the token round robin (D5, D37). Opt in with `TEST_RUNNER_HALO_MODEL_TESTS=1 make test`; never in CI.
/// Reads Halo's installed store only and needs Qwen3.5-4B there; it runs on the largest installed tier default that
/// admission lets run now (the 35B-A3B on a 48 GB Mac). Prints figures only, never prompt or reply text.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"), .serialized)
struct AskRealModelTests {
    let manager: ModelManager

    static var model: ModelSpec {
        ModelRegistry.languageModels.reversed().first {
            LLMRealModelTests.isInstalled($0)
                && LLMRealModelTests.admitsNow($0, context: 8_192, test: "AskRealModelTests")
        } ?? ModelRegistry.qwen35_4B
    }

    init() async throws {
        try #require(
            LLMRealModelTests.isInstalled(ModelRegistry.qwen35_4B), "Qwen3.5-4B must be installed in Halo's store")
        manager = ModelManager.production(
            gate: GPUGate(), defaults: UserDefaults(suiteName: "AskRealModelTests-\(UUID())")!)
        _ = await manager.activate(ActivateRequest(spec: Self.model, loadNow: true))
    }

    /// The instant of every text event of one request, so the first token and the gaps can be measured.
    final class Ticks: @unchecked Sendable {
        private let lock = NSLock()
        private var instants: [ContinuousClock.Instant] = []

        func record() {
            lock.withLock { instants.append(.now) }
        }

        var all: [ContinuousClock.Instant] { lock.withLock { instants } }

        var longestGap: Duration {
            let all = all
            return zip(all, all.dropFirst()).map { $1 - $0 }.max() ?? .zero
        }
    }

    func stream(_ messages: [LLMMessage], maxTokens: Int) async throws -> (LLMResult, Ticks, Duration) {
        let ticks = Ticks()
        let start = ContinuousClock.now
        let result = try await manager.generate(
            LLMRequest(role: .agent, messages: messages, maxTokens: maxTokens),
            events: { kind in
                if case .text = kind { ticks.record() }
            })
        let first = try #require(ticks.all.first, "no text event")
        return (result, ticks, first - start)
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    @Test func firstTokenForAOneStepAnswer() async throws {
        _ = try await stream([LLMMessage(role: .user, content: "Reply with one word: ready")], maxTokens: 8)
        let (result, _, first) = try await stream(
            [LLMMessage(role: .user, content: "Name one planet in the solar system.")], maxTokens: 32)
        #expect(result.finish != .cancelled)
        #expect(result.stats.promptTokens <= Generator.interactiveStepTokens)
        print(
            "askFirstToken model=\(result.stats.modelID) promptTokens=\(result.stats.promptTokens) firstTokenMs=\(Int(Self.seconds(first) * 1_000))"
        )
    }

    @Test func followUpFirstTokenOnASixTurnChat() async throws {
        let turn = String(repeating: "The release deck covers pricing, the timeline and the hiring plan. ", count: 20)
        var messages: [LLMMessage] = []
        for index in 1...5 {
            messages.append(LLMMessage(role: .user, content: "Question \(index). \(turn)"))
            messages.append(LLMMessage(role: .assistant, content: "Answer \(index). \(turn)"))
        }
        messages.append(LLMMessage(role: .user, content: "Question 6. What comes first in the deck?"))
        let (result, _, first) = try await stream(messages, maxTokens: 32)
        #expect(result.finish != .cancelled)
        #expect(result.stats.promptTokens > Generator.interactiveStepTokens)
        print(
            "askFollowUpFirstToken model=\(result.stats.modelID) turns=6 promptTokens=\(result.stats.promptTokens) firstTokenMs=\(Int(Self.seconds(first) * 1_000)) prefillTokPerSec=\(Int(result.stats.prefillTokensPerSecond))"
        )
    }

    @Test func twoStreamsShareTheTokenWithoutLongGaps() async throws {
        let manager = manager
        let ask: @Sendable (String) async throws -> (LLMResult, Ticks, ContinuousClock.Instant) = { topic in
            let ticks = Ticks()
            let result = try await manager.generate(
                LLMRequest(
                    role: .agent,
                    messages: [
                        LLMMessage(role: .user, content: "Write eight short sentences about \(topic).")
                    ], maxTokens: 160),
                events: { kind in
                    if case .text = kind { ticks.record() }
                })
            return (result, ticks, .now)
        }
        // One full prefill step, measured on this Mac now: a prompt of about one step and a one-token reply.
        let filler = String(repeating: "The deck covers pricing and the timeline. ", count: 60)
        let step = try await stream([LLMMessage(role: .user, content: filler)], maxTokens: 1)
        let stepSeconds = Self.seconds(step.2)
        let start = ContinuousClock.now
        async let one = ask("the ocean")
        async let two = ask("the mountains")
        let results = try await [one, two]
        let end = results.map(\.2).max() ?? .now
        let wall = Self.seconds(end - start)
        let total = Double(results.map(\.0.stats.generatedTokens).reduce(0, +)) / wall
        // Between two of its tokens a stream waits for the other's quantum (one prefill step or 16 decode steps,
        // whichever is longer on this Mac now) and then runs its own next decode step; plus 100 ms (D5, D37).
        let decodeStep = 1 / max(results.map(\.0.stats.decodeTokensPerSecond).min() ?? 0, 1)
        let bound = max(stepSeconds, 16 * decodeStep) + decodeStep + 0.1
        for (index, (result, ticks, _)) in results.enumerated() {
            let gap = Self.seconds(ticks.longestGap)
            #expect(result.finish != .cancelled)
            #expect(result.stats.decodeTokensPerSecond > 0)
            #expect(gap <= bound, "stream \(index + 1) longest gap \(gap) s over \(bound) s")
            print(
                "askTwoStreams stream=\(index + 1) decodeTokPerSec=\(Int(result.stats.decodeTokensPerSecond)) generated=\(result.stats.generatedTokens) longestGapMs=\(Int(gap * 1_000)) boundMs=\(Int(bound * 1_000))"
            )
        }
        print(
            "askTwoStreams totalTokPerSec=\(Int(total)) wallMs=\(Int(wall * 1_000)) stepPromptTokens=\(step.0.stats.promptTokens) stepMs=\(Int(stepSeconds * 1_000))"
        )
    }
}
