import Foundation
import HaloCore
import MLXLMCommon

/// A loaded model as the manager sees it. It holds MLX state, so it never leaves the `ModelManager` actor.
public protocol ResidentModel: AnyObject {
    var spec: ModelSpec { get }
    /// Bytes of its parameters.
    var bytes: Int64 { get }
    /// KV cache bytes per token of context, for admission.
    var kvBytesPerToken: Int64 { get }
    var tokenizer: any ChatTemplateTokenizer { get }
    /// How its chat template teaches it to call tools. Nil when the template teaches none that Halo can read.
    var toolCallFormat: ToolCallFormat? { get }
    /// Token ids that end a turn.
    var stopTokens: Set<Int> { get }
    /// A runner over a new, empty cache.
    func makeRunner(temperature: Double) throws -> any StepRunner
    /// `count` tokens of neutral text for calibration, the warm-up and the speed check.
    func fillerTokens(count: Int) -> [Int]
}

/// A loaded embedding model. It holds MLX state, so it never leaves the `ModelManager` actor.
public protocol ResidentEmbedder: AnyObject {
    /// The text as the model was trained to see it, cut to its window.
    func tokens(_ text: String, purpose: EmbeddingPurpose) -> [Int]
    /// One unit vector of `dimensions` per input, in order.
    func embed(_ inputs: [[Int]], dimensions: Int) throws -> [[Float]]
}

/// Loads verified models (D7). The production loader is Halo's bounded loader over MLX.
public protocol ModelLoading: Sendable {
    /// The config's `model_type` when the linked engine does not register it, else nil (D6 step 1).
    func unsupportedArchitecture(spec: ModelSpec, directory: URL) async -> String?
    /// Predicted resident bytes with `context` tokens of KV, for admission and beside-or-borrow (D5, D6).
    func predictedBytes(spec: ModelSpec, directory: URL, context: Int) -> Int64
    /// The tokenizer alone, built from the verified directory (the quick check's stage B).
    func tokenizer(directory: URL) async throws -> any ChatTemplateTokenizer
    func load(
        spec: ModelSpec, directory: URL, initiator: LoadInitiator, isolation: isolated (any Actor)?
    ) async throws -> any ResidentModel
    func loadEmbedder(
        spec: ModelSpec, directory: URL, initiator: LoadInitiator, isolation: isolated (any Actor)?
    ) async throws -> any ResidentEmbedder
}

/// Free memory for admission (D6): free plus inactive pages in production.
public protocol MemoryProbe: Sendable {
    /// `hw.memsize`.
    var memoryBytes: UInt64 { get }
    /// Metal's `recommendedMaxWorkingSetSize`.
    var workingSetBytes: UInt64 { get }
    func freeBytes() -> Int64
}

/// `xpc_transaction_begin` and `xpc_transaction_end` in production (D6).
public protocol TransactionHook: Sendable {
    func begin()
    func end()
}

/// MLX's allocator calls, injected so tests run without MLX.
public struct MLXMemoryHooks: Sendable {
    public var clearCache: @Sendable () -> Void
    public var resetPeak: @Sendable () -> Void
    public var peakBytes: @Sendable () -> Int64

    public init(
        clearCache: @escaping @Sendable () -> Void = {}, resetPeak: @escaping @Sendable () -> Void = {},
        peakBytes: @escaping @Sendable () -> Int64 = { 0 }
    ) {
        self.clearCache = clearCache
        self.resetPeak = resetPeak
        self.peakBytes = peakBytes
    }
}

/// The facts a speed measurement records about this Mac (D14).
public struct MachineInfo: Sendable {
    public var chip: String
    public var memoryGB: Int
    public var onCharger: @Sendable () -> Bool
    public var lowPower: @Sendable () -> Bool

    public init(
        chip: String, memoryGB: Int, onCharger: @escaping @Sendable () -> Bool = { true },
        lowPower: @escaping @Sendable () -> Bool = { false }
    ) {
        self.chip = chip
        self.memoryGB = memoryGB
        self.onCharger = onCharger
        self.lowPower = lowPower
    }
}
