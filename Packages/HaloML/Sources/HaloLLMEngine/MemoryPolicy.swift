import Foundation
import HaloCore
import MLX

/// MLX's memory limits in `HaloLLM.xpc` (add-llm-service D10). The cache limit follows the Mac's memory; the
/// cache is cleared after a prompt over 8,000 tokens, after every unload and at a pressure warning. The wired
/// limit is never set, so it stays 0: wired pages cannot be swapped (gap-whole-stack 2.5).
public enum MemoryPolicy {
    public static let mebibyte = 1 << 20
    /// The wired limit this policy sets: none.
    public static let wiredLimitBytes = 0
    /// A prompt longer than this clears MLX's cache when its request ends.
    public static let clearCacheAbovePromptTokens = 8_000

    /// 256 MiB below 32 GiB of memory, 512 MiB from 32 GiB, 1 GiB from 48 GiB.
    public static func cacheLimit(memoryBytes: UInt64) -> Int {
        let gibibyte = HardwareModelTiers.gibibyte
        if memoryBytes >= 48 * gibibyte { return 1_024 * mebibyte }
        if memoryBytes >= 32 * gibibyte { return 512 * mebibyte }
        return 256 * mebibyte
    }

    /// Sets the cache limit for this Mac. Called once at service start.
    public static func apply(memoryBytes: UInt64) {
        Memory.cacheLimit = cacheLimit(memoryBytes: memoryBytes)
    }
}
