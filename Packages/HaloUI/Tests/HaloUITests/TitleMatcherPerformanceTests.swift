import Foundation
import Testing

@testable import HaloUI

/// Opt-in (design.md D19): runs only with `HALO_PERF_TESTS=1`, never in CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_PERF_TESTS"] == "1"))
struct TitleMatcherPerformanceTests {
    @Test func p95PerKeystrokeUnder16Milliseconds() {
        var generator = SeededGenerator(seed: 42)
        let words = [
            "plan", "quarterly", "pricing", "review", "café", "design", "notes", "meeting", "halo", "roadmap",
            "budget", "hiring", "launch", "retro", "draft", "agenda", "ideas", "research", "summary", "follow-up",
        ]
        let titles = (0..<10_000).map { index in
            let count = Int.random(in: 2...6, using: &generator)
            let title = (0..<count).map { _ in words.randomElement(using: &generator)! }.joined(separator: " ")
            return TitleCandidate(
                id: "\(index)", title: title.capitalized, createdAt: Date(timeIntervalSince1970: Double(index)))
        }
        let matcher = TitleMatcher(titles)
        var samples: [Double] = []
        for query in ["quarterly plan", "pricing review", "cafe notes", "roadmap draft", "hiring retro"] {
            for end in 1...query.count {
                let prefix = String(query.prefix(end))
                let start = DispatchTime.now().uptimeNanoseconds
                _ = matcher.rank(prefix, limit: CommandOverlayState.resultLimit)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
        }
        samples.sort()
        let p95 = samples[Int(Double(samples.count - 1) * 0.95)]
        print("matcher p95 \(p95) ms")
        #expect(p95 < 16, "p95 \(p95) ms")
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
