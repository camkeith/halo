/// RAM tiers from synthesis section 2.5, chosen from `hw.memsize` bytes.
public enum HardwareTier: String, Sendable, Equatable {
    /// 8 GB Essentials, and anything under 16 GiB. There is no smaller row.
    case essentials
    /// 16 GB.
    case gigabytes16
    /// 24 GB.
    case gigabytes24
    /// 32 GB.
    case gigabytes32
    /// 48 GB and up.
    case gigabytes48
}

/// A column of the synthesis section 2.5 table.
public enum ModelRole: String, Sendable, Equatable, CaseIterable {
    case cleanup
    case notes
    case agent
    case rewrite
    case embeddings
}

/// The model a tier recommends for one role. Nil when that role is off.
public struct RoleRecommendation: Sendable, Equatable {
    public var role: ModelRole
    public var modelID: String?

    public init(role: ModelRole, modelID: String?) {
        self.role = role
        self.modelID = modelID
    }
}

/// The tier and the recommended model id for each synthesis role.
public struct HardwareModelRecommendation: Sendable, Equatable {
    public var tier: HardwareTier
    public var roles: [RoleRecommendation]
    /// The resident assistant (notes, and on 16 GB and up the shared model).
    public var assistantModelID: String
    /// The short name of `assistantModelID`.
    public var assistantName: String

    public init(
        tier: HardwareTier, roles: [RoleRecommendation], assistantModelID: String, assistantName: String
    ) {
        self.tier = tier
        self.roles = roles
        self.assistantModelID = assistantModelID
        self.assistantName = assistantName
    }

    public func modelID(for role: ModelRole) -> String? {
        roles.first { $0.role == role }?.modelID
    }
}

/// Pure tier selection. Callers pass `hw.memsize` bytes. This type never reads the live Mac.
public enum HardwareModelTiers {
    /// One gibibyte. An "8 GB" Apple silicon Mac reports `8 * gibibyte` from `sysctl hw.memsize`.
    public static let gibibyte: UInt64 = 1024 * 1024 * 1024

    /// Parakeet Ultra, the speech model every Mac starts with checked.
    public static let speechModelID = "parakeet-ultra-coreml"
    /// s1-mini, cleanup on every documented tier.
    public static let cleanupModelID = "s1-mini-q4km"

    /// `mlx-community/Qwen3.5-4B-MLX-4bit` (D10).
    public static let qwen4B = "mlx-community/Qwen3.5-4B-MLX-4bit"
    /// `mlx-community/Qwen3.5-9B-4bit` (D10).
    public static let qwen9B = "mlx-community/Qwen3.5-9B-4bit"
    /// `Thuul/Qwen4-35B-A3B-mlx-3bit-dwq` (D10): the smaller Qwen4 build. No tier recommends
    /// it: it can be installed by hand, also on a 32 GB Mac, where it has not run yet (update-model-picks D1).
    public static let qwen4Compact = "Thuul/Qwen4-35B-A3B-mlx-3bit-dwq"
    /// `mlx-community/Qwen4-35B-A3B-4bit-text` (D10).
    public static let qwen4 = "mlx-community/Qwen4-35B-A3B-4bit-text"
    /// `mlx-community/Qwen3.6-35B-A3B-4bit`, the 48 GB default before Qwen4. It stays installable.
    public static let qwen35B = "mlx-community/Qwen3.6-35B-A3B-4bit"
    /// EmbeddingGemma 2 text path (D12).
    public static let embeddingGemma = "mlx-community/embeddinggemma-2-bf16"

    /// Shown above the checklist while the checks still match this Mac's recommendation.
    public static let matchedLine = "Recommended for this Mac."
    /// Shown in that spot when `hw.memsize` cannot be read and the checks still match the fallback.
    public static let unavailableLine = "A model recommendation is unavailable on this Mac."

    /// The largest documented tier for `memoryBytes`.
    ///
    /// 24 and 32 GiB share Qwen3.5-9B. They stay separate because a 35B build can fit the budget from 32 GiB up,
    /// and `CatalogRanking` must not offer one below 48 GiB (update-model-picks D1).
    public static func recommend(memoryBytes: UInt64) -> HardwareModelRecommendation {
        let tier: HardwareTier
        if memoryBytes >= 48 * gibibyte {
            tier = .gigabytes48
        } else if memoryBytes >= 32 * gibibyte {
            tier = .gigabytes32
        } else if memoryBytes >= 24 * gibibyte {
            tier = .gigabytes24
        } else if memoryBytes >= 16 * gibibyte {
            tier = .gigabytes16
        } else {
            tier = .essentials
        }
        return recommendation(for: tier)
    }

    /// Downloadable ids to check before the user changes anything, in `downloadableIDs` order.
    ///
    /// Speech is included on every Mac. Cleanup is included on every documented tier and when memory is
    /// unknown, which keeps the existing onboarding pair. The assistant is included only when its id is
    /// already in `downloadableIDs`. An unpinned assistant is not a row.
    public static func defaultSelection(memoryBytes: UInt64?, downloadableIDs: [String]) -> [String] {
        var wanted: Set<String> = [speechModelID, cleanupModelID]
        if let memoryBytes {
            wanted.insert(recommend(memoryBytes: memoryBytes).assistantModelID)
        }
        return downloadableIDs.filter { wanted.contains($0) }
    }

    /// The saved checklist when the user has changed a check, otherwise the tier default.
    /// Saved ids that are not downloadable are dropped. Order follows `downloadableIDs`.
    public static func resolvedSelection(
        memoryBytes: UInt64?, downloadableIDs: [String], saved: [String]?
    ) -> [String] {
        guard let saved else { return defaultSelection(memoryBytes: memoryBytes, downloadableIDs: downloadableIDs) }
        let kept = Set(saved)
        return downloadableIDs.filter { kept.contains($0) }
    }

    /// The one line above the list, or nil once the checks no longer match the recommendation.
    public static func visibleLine(selectionMatches: Bool, memoryKnown: Bool) -> String? {
        guard selectionMatches else { return nil }
        return memoryKnown ? matchedLine : unavailableLine
    }

    private static func recommendation(for tier: HardwareTier) -> HardwareModelRecommendation {
        let assistant: (id: String, name: String)
        let agentAndRewrite: String?
        switch tier {
        case .essentials, .gigabytes16:
            assistant = (qwen4B, "Qwen3.5-4B")
            agentAndRewrite = tier == .essentials ? nil : qwen4B
        case .gigabytes24, .gigabytes32:
            assistant = (qwen9B, "Qwen3.5-9B")
            agentAndRewrite = qwen9B
        case .gigabytes48:
            assistant = (qwen4, "Qwen4-35B-A3B")
            agentAndRewrite = qwen4
        }
        let roles = [
            RoleRecommendation(role: .cleanup, modelID: cleanupModelID),
            RoleRecommendation(role: .notes, modelID: assistant.id),
            RoleRecommendation(role: .agent, modelID: agentAndRewrite),
            RoleRecommendation(role: .rewrite, modelID: agentAndRewrite),
            RoleRecommendation(role: .embeddings, modelID: embeddingGemma),
        ]
        return HardwareModelRecommendation(
            tier: tier, roles: roles, assistantModelID: assistant.id, assistantName: assistant.name)
    }
}
