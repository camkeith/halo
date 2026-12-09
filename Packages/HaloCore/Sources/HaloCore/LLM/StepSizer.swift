/// Closed-loop background prefill step sizing (add-llm-service D8, synthesis D9): each step is
/// `clamp(80 ms / EWMA(ms per token), 16, 512)` tokens, and the step after one over 120 ms or a thermal rise is
/// halved. Seeded from the per-chip calibration of the model and engine version.
public struct StepSizer: Sendable {
    public static let targetMilliseconds = 80.0
    public static let slowStepMilliseconds = 120.0
    public static let weight = 0.3
    public static let minimumTokens = 16
    public static let maximumTokens = 512

    public private(set) var millisecondsPerToken: Double
    private var halveNext = false

    public init(seedMsPerToken: Double) {
        millisecondsPerToken = seedMsPerToken
    }

    /// Tokens for the next step.
    public func nextTokens() -> Int {
        let rule =
            millisecondsPerToken > 0 ? Self.targetMilliseconds / millisecondsPerToken : Double(Self.maximumTokens)
        var tokens = min(max(Int(rule), Self.minimumTokens), Self.maximumTokens)
        if halveNext {
            tokens = max(tokens / 2, Self.minimumTokens)
        }
        return tokens
    }

    /// Feeds one finished step into the EWMA.
    public mutating func record(tokens: Int, milliseconds: Double, thermalRose: Bool) {
        if tokens > 0 {
            let sample = milliseconds / Double(tokens)
            millisecondsPerToken = Self.weight * sample + (1 - Self.weight) * millisecondsPerToken
        }
        halveNext = milliseconds > Self.slowStepMilliseconds || thermalRose
    }
}
