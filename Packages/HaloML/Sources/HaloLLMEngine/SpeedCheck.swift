import Foundation
import HaloCore

/// The speed check after a quick check passes (add-llm-service D14): after a discarded warm-up, three runs of a
/// 2,048-token prefill at step 512 and a 128-token greedy decode, or two runs when one takes over 10 s; median
/// rates and their spread. Each run's time is its step time only, so time paused for dictation is excluded.
public enum SpeedCheck {
    public static let promptTokens = 2_048
    public static let decodeTokens = 128
    public static let stepTokens = 512
    public static let repetitions = 3
    public static let longRunSeconds = 10.0

    public struct Run: Sendable, Equatable {
        public var prefillTokensPerSecond: Double
        public var decodeTokensPerSecond: Double
        /// Step time only.
        public var seconds: Double

        public init(prefillTokensPerSecond: Double, decodeTokensPerSecond: Double, seconds: Double) {
            self.prefillTokensPerSecond = prefillTokensPerSecond
            self.decodeTokensPerSecond = decodeTokensPerSecond
            self.seconds = seconds
        }

        public init(_ output: GenerationOutput) {
            self.init(
                prefillTokensPerSecond: output.prefillTokensPerSecond,
                decodeTokensPerSecond: output.decodeTokensPerSecond,
                seconds: output.prefillSeconds + output.decodeSeconds)
        }
    }

    public struct Summary: Sendable, Equatable {
        public var prefillTokensPerSecond: Double
        public var decodeTokensPerSecond: Double
        /// `(max - min) / median` of the decode rate, in percent.
        public var spreadPercent: Double
        public var runs: Int
    }

    /// The generation parameters of one run: exactly 128 decoded tokens, no stop token.
    public static let parameters = GenerationParameters(
        maxTokens: decodeTokens, stopTokens: [], role: .notes, stepTokens: stepTokens)

    /// Runs `run` three times, or twice when a run passes 10 s.
    public static func measure(
        _ run: () async throws -> Run, isolation: isolated (any Actor)? = #isolation
    ) async throws -> Summary {
        var runs: [Run] = []
        while runs.count < repetitions {
            runs.append(try await run())
            if runs.count == 2, runs.contains(where: { $0.seconds > longRunSeconds }) { break }
        }
        let decode = runs.map(\.decodeTokensPerSecond)
        let decodeMedian = median(decode)
        let spread = decodeMedian > 0 ? ((decode.max() ?? 0) - (decode.min() ?? 0)) / decodeMedian * 100 : 0
        return Summary(
            prefillTokensPerSecond: median(runs.map(\.prefillTokensPerSecond)), decodeTokensPerSecond: decodeMedian,
            spreadPercent: spread, runs: runs.count)
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
