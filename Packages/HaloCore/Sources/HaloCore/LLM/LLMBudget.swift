/// How much memory language models may plan for on this Mac (add-llm-service D5). Pure; callers pass `hw.memsize`
/// and Metal's `recommendedMaxWorkingSetSize`.
public enum LLMBudget {
    /// `min(workingSet, memory - 8 GiB) - 2 GiB` from 16 GiB of memory up; nil below, where there is no static
    /// budget and admission alone decides.
    public static func bytes(memoryBytes: UInt64, workingSetBytes: UInt64) -> Int64? {
        let gibibyte = HardwareModelTiers.gibibyte
        guard memoryBytes >= 16 * gibibyte else { return nil }
        return Int64(min(workingSetBytes, memoryBytes - 8 * gibibyte)) - Int64(2 * gibibyte)
    }
}

/// A model's memory geometry, computed from its `config.json` and safetensors index (D5) and kept in the catalog.
public struct ModelGeometry: Codable, Hashable, Sendable {
    /// Bytes of the tensors the text path keeps after sanitize.
    public var textWeightBytes: Int64
    /// Bytes read per decoded token: a dense checkpoint's total safetensors bytes, or a MoE model's active bytes
    /// per token (D14).
    public var decodeBytesPerToken: Int64
    /// KV cache bytes per token of context.
    public var kvBytesPerToken: Int64
    /// Context-independent state, for example linear-attention states.
    public var fixedStateBytes: Int64
    public var maxContext: Int

    public init(
        textWeightBytes: Int64, decodeBytesPerToken: Int64, kvBytesPerToken: Int64, fixedStateBytes: Int64,
        maxContext: Int
    ) {
        self.textWeightBytes = textWeightBytes
        self.decodeBytesPerToken = decodeBytesPerToken
        self.kvBytesPerToken = kvBytesPerToken
        self.fixedStateBytes = fixedStateBytes
        self.maxContext = maxContext
    }
}

/// The fit formula (D5), refitted by task 9.4 (K7) on the three tier defaults in Swift at step 512 and 2k, 16k and
/// 40k tokens: `textWeightBytes + 0.6 GiB + fixedStateBytes + kvBytesPerToken x context + prefillTransient`. Halo's
/// loader holds one copy of the weights, so the models design's 1.1 x weights overstated the 35B-A3B by about 2 GB.
/// The prefill transient is the step's activations plus a buffer that grows with the KV cache (82% of the cache in
/// every measurement). Every prediction was within 0.2 GB of its measured peak.
public enum FitEstimator {
    /// Job contexts in tokens (D5).
    public static let notesContext = 40_000
    public static let agentContext = 16_000
    public static let rewriteContext = 8_000
    /// Interactive prefill step, and the step the formula is quoted at (D8).
    public static let stepTokens = 512

    /// 0.6 GiB of runtime overhead.
    public static let runtimeBytes: Int64 = 644_245_094
    /// Prefill activations per token of step (task 9.4).
    public static let prefillTransientBytesPerStepToken: Int64 = 383_000
    /// The share of the KV cache that prefill holds again while it runs, in percent (task 9.4).
    public static let kvTransientPercent: Int64 = 82

    public static func prefillTransient(stepTokens: Int, context: Int, kvBytesPerToken: Int64) -> Int64 {
        prefillTransientBytesPerStepToken * Int64(stepTokens) + kvBytesPerToken * Int64(context) * kvTransientPercent
            / 100
    }

    /// Predicted resident peak for `context` tokens prefilled in `stepTokens` steps.
    public static func resident(geometry: ModelGeometry, context: Int, stepTokens: Int = stepTokens) -> Int64 {
        geometry.textWeightBytes + runtimeBytes + geometry.fixedStateBytes + geometry.kvBytesPerToken * Int64(context)
            + prefillTransient(stepTokens: stepTokens, context: context, kvBytesPerToken: geometry.kvBytesPerToken)
    }
}

/// Admission (D6): a load or generation starts only when free plus inactive memory covers its peak plus a margin.
public enum Admission {
    /// 1 GiB, or 0.5 GiB on Macs with less than 16 GiB of memory.
    public static func margin(memoryBytes: UInt64) -> Int64 {
        let gibibyte = HardwareModelTiers.gibibyte
        return memoryBytes < 16 * gibibyte ? Int64(gibibyte / 2) : Int64(gibibyte)
    }

    public static func admits(freeBytes: Int64, peakBytes: Int64, memoryBytes: UInt64) -> Bool {
        freeBytes >= peakBytes + margin(memoryBytes: memoryBytes)
    }
}

/// Where a second model goes (D6).
public enum ResidencyPlan: String, Codable, Hashable, Sendable {
    /// Resident beside the main model.
    case beside
    /// Unloads the main model while in use; the main model returns later.
    case borrow
    /// No second model on this Mac.
    case refused
}

public enum ResidencyPlanner {
    /// Beside when both fit the budget at their contexts plus the margin and admission passes for the second
    /// model; otherwise borrow on 16 GiB and up; refused below. `mainBytes` is the main model at the notes
    /// context, `secondBytes` the second model at its job's context, `freeBytes` free plus inactive memory now.
    public static func plan(
        memoryBytes: UInt64, budgetBytes: Int64?, mainBytes: Int64, secondBytes: Int64, freeBytes: Int64
    ) -> ResidencyPlan {
        guard memoryBytes >= 16 * HardwareModelTiers.gibibyte else { return .refused }
        let margin = Admission.margin(memoryBytes: memoryBytes)
        if let budgetBytes, secondBytes + mainBytes + margin <= budgetBytes,
            Admission.admits(freeBytes: freeBytes, peakBytes: secondBytes, memoryBytes: memoryBytes)
        {
            return .beside
        }
        return .borrow
    }
}

/// The live line on Macs below 16 GiB, which have no static budget (D5).
public enum EightGigabyteVerdict {
    /// The 4B at the rewrite context plus the 0.5 GiB margin, about 4.8 GB (D5). The refitted formula gives 4.89 GB
    /// over the 4B's file bytes (what the service's admission counts) and 4.22 GB over its resident text weights.
    public static let neededBytes: Int64 = 4_800_000_000
    public static let runsNow = "Runs now"

    /// "Runs now", or how much to free, rounded up to 0.1 GB (decimal).
    public static func sentence(freeBytes: Int64) -> String {
        let missing = neededBytes - freeBytes
        guard missing > 0 else { return runsNow }
        let tenths = (missing + 99_999_999) / 100_000_000
        return "Close other apps to free about \(tenths / 10).\(tenths % 10) GB."
    }
}
