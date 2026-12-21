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

    /// Operations per GPU command buffer below 24 GiB of memory; nil keeps MLX's own 40 or 50. A buffer's
    /// intermediate arrays stay allocated until it finishes, so short ones lower the peak of a prefill step
    /// (Qwen3.5-4B, 512 tokens: 3,663 to 3,352 MB against 40) at the same speed.
    public static func operationsPerBuffer(memoryBytes: UInt64) -> Int? {
        memoryBytes < 24 * HardwareModelTiers.gibibyte ? 10 : nil
    }

    /// Sets the limits for this Mac. Called once at service start, before MLX reads its environment.
    public static func apply(memoryBytes: UInt64) {
        if let operations = operationsPerBuffer(memoryBytes: memoryBytes) {
            setenv("MLX_MAX_OPS_PER_BUFFER", String(operations), 0)
        }
        Memory.cacheLimit = cacheLimit(memoryBytes: memoryBytes)
    }
}
