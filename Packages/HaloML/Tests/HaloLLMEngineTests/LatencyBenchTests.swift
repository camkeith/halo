#if DEBUG
    import Testing

    @testable import HaloLLMEngine

    /// The bench's arm without kept states (speed-up-answers 2.10): only the `ttft` scenarios change.
    @Suite struct LatencyBenchTests {
        @Test func withoutKeepingOnlyTheFirstTokenScenariosSendNoCount() {
            let scenarios = ["load", "ttft300", "ttft2000", "ttft8000", "ask1", "ask4", "next1", "next2"]
            #expect(scenarios.map { LatencyBench.removals($0, keepsTTFT: true) } == Array(repeating: 0, count: 8))
            #expect(
                scenarios.map { LatencyBench.removals($0, keepsTTFT: false) }
                    == [0, nil, nil, nil, 0, 0, 0, 0])
        }
    }
#endif
