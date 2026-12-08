/// An Apple silicon chip as the speed estimate sees it (add-llm-service D14).
public struct ChipProfile: Hashable, Sendable {
    /// The `machdep.cpu.brand_string` name, for example "Apple M4 Max".
    public var name: String
    public var bandwidthBytesPerSecond: Double
    /// Max and Ultra chips, whose notes target is 10 s instead of 60 s (D15).
    public var maxClass: Bool
    /// Slowdown against the M4 Max from gap-whole-stack-budget-min-hardware 6.1 (llama.cpp pp512 and tg128);
    /// nil where that table has no row.
    public var prefillSlowdown: Double?
    public var decodeSlowdown: Double?

    public init(
        name: String, bandwidthBytesPerSecond: Double, maxClass: Bool, prefillSlowdown: Double?,
        decodeSlowdown: Double?
    ) {
        self.name = name
        self.bandwidthBytesPerSecond = bandwidthBytesPerSecond
        self.maxClass = maxClass
        self.prefillSlowdown = prefillSlowdown
        self.decodeSlowdown = decodeSlowdown
    }

    /// The reference chip of the lab and of the 0.65 and 0.33 factors.
    public static let m4Max = ChipProfile(
        name: "Apple M4 Max", bandwidthBytesPerSecond: 546e9, maxClass: true, prefillSlowdown: 1, decodeSlowdown: 1)
    public static let m1 = ChipProfile(
        name: "Apple M1", bandwidthBytesPerSecond: 68.25e9, maxClass: false, prefillSlowdown: 8.2, decodeSlowdown: 5.9)
    public static let m2 = ChipProfile(
        name: "Apple M2", bandwidthBytesPerSecond: 100e9, maxClass: false, prefillSlowdown: 6.1, decodeSlowdown: 3.8)
    public static let m3 = ChipProfile(
        name: "Apple M3", bandwidthBytesPerSecond: 100e9, maxClass: false, prefillSlowdown: 4.7, decodeSlowdown: 3.9)
    public static let m4 = ChipProfile(
        name: "Apple M4", bandwidthBytesPerSecond: 120e9, maxClass: false, prefillSlowdown: 4.0, decodeSlowdown: 3.4)
    public static let m5 = ChipProfile(
        name: "Apple M5", bandwidthBytesPerSecond: 153e9, maxClass: false, prefillSlowdown: 1.2, decodeSlowdown: 2.6)
    public static let a18Pro = ChipProfile(
        name: "Apple A18 Pro", bandwidthBytesPerSecond: 60e9, maxClass: false, prefillSlowdown: nil,
        decodeSlowdown: nil)

    public static let table: [ChipProfile] = [m4Max, m1, m2, m3, m4, m5, a18Pro]

    /// The profile whose name equals `brand`, or nil for a chip the table does not list.
    public static func named(_ brand: String) -> ChipProfile? {
        table.first { $0.name == brand }
    }
}

/// Dense or mixture-of-experts: the bandwidth rule's factor differs (D14).
public enum ModelArchitectureClass: String, Codable, Hashable, Sendable {
    case dense, moe
}

/// Prefill and decode rates for one model on one chip, and where they came from.
public struct SpeedEstimate: Hashable, Sendable {
    public enum Source: String, Hashable, Sendable {
        /// Measured by a speed check on this Mac.
        case here
        /// Scaled from the lab or computed by the bandwidth rule; shown as "est.".
        case estimate
    }

    public var prefillTokPerSec: Double
    public var decodeTokPerSec: Double
    public var source: Source

    public init(prefillTokPerSec: Double, decodeTokPerSec: Double, source: Source) {
        self.prefillTokPerSec = prefillTokPerSec
        self.decodeTokPerSec = decodeTokPerSec
        self.source = source
    }

    /// Seconds for `promptTokens` of prefill and `answerTokens` of decode.
    public func seconds(promptTokens: Int, answerTokens: Int) -> Double {
        Double(promptTokens) / prefillTokPerSec + Double(answerTokens) / decodeTokPerSec
    }

    /// The pane's figure: a 300-token answer after a 2,000-token prompt.
    public var secondsPerAnswer: Double {
        seconds(promptTokens: SpeedEstimator.answerPromptTokens, answerTokens: SpeedEstimator.answerTokens)
    }
}

/// The one function that gives a speed before a measurement (D14): measured here wins; else the lab figure scaled
/// by the chip ratios of gap-whole-stack 6.1; else the bandwidth rule over `ModelGeometry.decodeBytesPerToken`.
public enum SpeedEstimator {
    public static let answerPromptTokens = 2_000
    public static let answerTokens = 300
    /// Dense: 0.65 x bandwidth / total safetensors bytes (117 tok/s for the 4B on the M4 Max against 119 measured).
    public static let denseFactor = 0.65
    /// MoE: 0.33 x bandwidth / active bytes per token (110 tok/s for the 35B-A3B against 110 measured).
    public static let moeFactor = 0.33
    /// Prefill tokens per decode token on the reference chip, from the 4B on the M4 Max (1,800 tok/s prefill at a
    /// 4k prompt against 119 tok/s decode, gap-whole-stack 6.2).
    public static let prefillPerDecodeToken = 15.0
    /// The speed check protocol (D14).
    public static let speedCheckPrefillTokens = 2_048
    public static let speedCheckDecodeTokens = 128
    public static let speedCheckRuns = 3
    /// The quick check's protocol reply is at most 16 tokens (D13).
    public static let quickCheckDecodeTokens = 16

    public enum CheckKind: Sendable {
        case quick, speed
    }

    /// Rates for `model` on `chip`. `measured` is this Mac's speed check of that model on this engine, `lab` the
    /// catalog's measurement on the lab chip.
    public static func rates(
        model: String, geometry: ModelGeometry, architecture: ModelArchitectureClass, chip: ChipProfile,
        measured: SpeedMeasurement?, lab: SpeedMeasurement?
    ) -> SpeedEstimate {
        if let measured, measured.modelID == model {
            return SpeedEstimate(
                prefillTokPerSec: measured.prefillTokPerSec, decodeTokPerSec: measured.decodeTokPerSec, source: .here)
        }
        if let lab, lab.modelID == model, let labChip = ChipProfile.named(lab.chip),
            let labPrefill = labChip.prefillSlowdown, let labDecode = labChip.decodeSlowdown,
            let prefill = chip.prefillSlowdown, let decode = chip.decodeSlowdown
        {
            return SpeedEstimate(
                prefillTokPerSec: lab.prefillTokPerSec * labPrefill / prefill,
                decodeTokPerSec: lab.decodeTokPerSec * labDecode / decode, source: .estimate)
        }
        let factor = architecture == .dense ? denseFactor : moeFactor
        let decode = factor * chip.bandwidthBytesPerSecond / Double(max(geometry.decodeBytesPerToken, 1))
        var prefill = decode * prefillPerDecodeToken
        if let prefillSlowdown = chip.prefillSlowdown, let decodeSlowdown = chip.decodeSlowdown {
            prefill *= decodeSlowdown / prefillSlowdown
        }
        return SpeedEstimate(prefillTokPerSec: prefill, decodeTokPerSec: decode, source: .estimate)
    }

    /// Seconds for a 300-token answer after a 2,000-token prompt, and whether it was measured here.
    public static func secondsPerAnswer(
        model: String, geometry: ModelGeometry, architecture: ModelArchitectureClass, chip: ChipProfile,
        measured: SpeedMeasurement?, lab: SpeedMeasurement?
    ) -> (seconds: Double, source: SpeedEstimate.Source) {
        let estimate = rates(
            model: model, geometry: geometry, architecture: architecture, chip: chip, measured: measured, lab: lab)
        return (estimate.secondsPerAnswer, estimate.source)
    }

    /// `textWeightBytes / measuredRate`, where the rate is this Mac's load bytes per second for the same initiator
    /// class; nil before any load was measured here.
    public static func loadSeconds(textWeightBytes: Int64, measuredRate: Double?) -> Double? {
        guard let measuredRate, measuredRate > 0 else { return nil }
        return Double(textWeightBytes) / measuredRate
    }

    /// The quick check: load plus 16 decode tokens. The speed check: load plus three runs of a 2,048-token prefill
    /// and a 128-token decode. Nil when `loadSeconds` is nil, so copy omits its "about N s" clause.
    public static func checkSeconds(kind: CheckKind, loadSeconds: Double?, rates: SpeedEstimate) -> Double? {
        guard let loadSeconds else { return nil }
        switch kind {
        case .quick:
            return loadSeconds + Double(quickCheckDecodeTokens) / rates.decodeTokPerSec
        case .speed:
            let run = rates.seconds(promptTokens: speedCheckPrefillTokens, answerTokens: speedCheckDecodeTokens)
            return loadSeconds + Double(speedCheckRuns) * run
        }
    }
}
