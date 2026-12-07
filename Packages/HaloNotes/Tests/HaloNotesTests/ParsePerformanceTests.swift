import Foundation
import HaloNotes
import Testing

/// The full-parse budget (design K12): 20 parses of the 50,000-word fixture, p95
/// under 150 ms in a release build. Opt-in, never in CI:
/// `HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloNotes --filter ParsePerformanceTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct ParsePerformanceTests {
    @Test func fiftyThousandWordParseIsUnderBudget() {
        let text = NoteFixture.large(words: 50_000, seed: 15)
        var blockCount = HaloMarkdown.parse(text).blocks.count
        var samples: [Double] = []
        for _ in 0..<20 {
            let start = ContinuousClock.now
            blockCount += HaloMarkdown.parse(text).blocks.count
            let elapsed = ContinuousClock.now - start
            samples.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
        }
        let sorted = samples.sorted()
        let p50 = sorted[sorted.count / 2 - 1]
        let p95 = sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
        let bytes = text.utf8.count
        print(
            "ParsePerformanceTests bytes=\(bytes) runs=\(sorted.count) "
                + String(format: "p50=%.1fms p95=%.1fms max=%.1fms", p50, p95, sorted.last ?? 0))
        #expect(blockCount > 0)
        #expect(p95 < 150)
    }
}
