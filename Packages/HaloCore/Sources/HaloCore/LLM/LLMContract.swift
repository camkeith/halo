import Foundation

// The language model service's typed contract (add-llm-service D3). Every value crosses XPC as JSON `Data`, like
// the speech contract. No file path crosses: a model is named by its `ModelSpec`, and the service computes the
// install directory itself. No prompt or output text is ever logged on either side (D19).

extension ModelRole: Codable {
    /// `rewrite` and `agent` are interactive and preempt background work; `notes`, `embeddings` and `cleanup` are
    /// background (D3).
    public var isInteractive: Bool {
        switch self {
        case .rewrite, .agent: true
        case .notes, .embeddings, .cleanup: false
        }
    }
}

/// One chat message. A `tool` message holds the result of one tool call.
public struct LLMMessage: Codable, Hashable, Sendable {
    public enum Role: String, Codable, Hashable, Sendable {
        case system, user, assistant, tool
    }

    public var role: Role
    public var content: String
    /// The calls in an earlier reply of this run: its `LLMResult.calls` (add-agent-tools D2). The model's chat template
    /// writes their marks, so no text that a model wrote is sent back with marks of its own.
    public var calls: [LLMToolCall]?

    public init(role: Role, content: String, calls: [LLMToolCall]? = nil) {
        self.role = role
        self.content = content
        self.calls = calls
    }
}

/// A tool the model may call (add-agent-tools D2).
public struct LLMTool: Codable, Hashable, Sendable {
    public var name: String
    public var description: String
    /// The arguments as JSON Schema text. The model reads its keys in the order written here.
    public var parameters: String

    public init(name: String, description: String, parameters: String) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// One call the model wrote. The service has read it, but not checked its arguments against the tool.
public struct LLMToolCall: Codable, Hashable, Sendable {
    public var name: String
    /// A JSON object with sorted keys, so equal calls have equal text.
    public var arguments: String

    public init(name: String, arguments: String) {
        self.name = name
        self.arguments = arguments
    }
}

/// A generation request. It has no schema field: Halo does not use mlx-swift-lm's constrained decoding, so a caller
/// that needs JSON validates the text after generation (D3). Thinking is always off for Qwen renders.
public struct LLMRequest: Codable, Hashable, Sendable {
    public var id: UUID
    public var role: ModelRole
    public var messages: [LLMMessage]
    public var maxTokens: Int
    public var temperature: Double
    /// If supplied, do not render or generate against any other model.
    public var expectedModelID: ModelSpec.ID? = nil
    /// The tools the model may call. Nil renders, reads and encodes the request as before tools existed. An empty list
    /// offers none, as in the last round of a run, and still keeps a call that the model writes out of the text.
    public var tools: [LLMTool]? = nil
    /// How many times the app had removed text from what Ask may read when it began to read the library for this
    /// request (speed-up-answers D6). With it, an Ask request may start from what the service kept of the last one and
    /// leaves its own; nil uses and leaves nothing.
    public var removals: Int? = nil

    public init(id: UUID = UUID(), role: ModelRole, messages: [LLMMessage], maxTokens: Int, temperature: Double = 0) {
        self.id = id
        self.role = role
        self.messages = messages
        self.maxTokens = maxTokens
        self.temperature = temperature
    }
}

/// Why a generation ended.
public enum LLMFinish: String, Codable, Hashable, Sendable {
    case stop, length, cancelled
}

/// Figures about one generation. No text and no text length; `modelID` is the only string.
public struct LLMStats: Codable, Hashable, Sendable {
    public var modelID: String
    public var promptTokens: Int
    public var generatedTokens: Int
    /// 0 when the model was already resident.
    public var loadMilliseconds: Int
    public var timeToFirstTokenMilliseconds: Int
    public var prefillTokensPerSecond: Double
    public var decodeTokensPerSecond: Double
    public var peakBytes: Int64
    public var preemptions: Int
    public var guardWaits: Int

    public init(
        modelID: String, promptTokens: Int = 0, generatedTokens: Int = 0, loadMilliseconds: Int = 0,
        timeToFirstTokenMilliseconds: Int = 0, prefillTokensPerSecond: Double = 0, decodeTokensPerSecond: Double = 0,
        peakBytes: Int64 = 0, preemptions: Int = 0, guardWaits: Int = 0
    ) {
        self.modelID = modelID
        self.promptTokens = promptTokens
        self.generatedTokens = generatedTokens
        self.loadMilliseconds = loadMilliseconds
        self.timeToFirstTokenMilliseconds = timeToFirstTokenMilliseconds
        self.prefillTokensPerSecond = prefillTokensPerSecond
        self.decodeTokensPerSecond = decodeTokensPerSecond
        self.peakBytes = peakBytes
        self.preemptions = preemptions
        self.guardWaits = guardWaits
    }
}

/// The reply to `generate`.
public struct LLMResult: Codable, Hashable, Sendable {
    /// With tools, the text outside the calls.
    public var text: String
    public var finish: LLMFinish
    public var stats: LLMStats
    /// The calls the model wrote, in order. A call in a closed code span or fence is a quotation and stays in `text`.
    public var calls: [LLMToolCall]
    /// Calls that do not run and are not in `text`: cut off, malformed, after an unreadable one, or naming a tool that
    /// was not offered.
    public var malformedCalls: Int

    public init(
        text: String, finish: LLMFinish, stats: LLMStats, calls: [LLMToolCall] = [], malformedCalls: Int = 0
    ) {
        self.text = text
        self.finish = finish
        self.stats = stats
        self.calls = calls
        self.malformedCalls = malformedCalls
    }

    /// The result of a call that ended before the service replied (D3).
    public static func cancelled(modelID: String = "") -> LLMResult {
        LLMResult(text: "", finish: .cancelled, stats: LLMStats(modelID: modelID))
    }
}

/// Where a streaming generation is (add-ask D4). Every phase is a preview; the final `LLMResult` is authoritative.
public enum LLMPhase: Codable, Hashable, Sendable {
    /// The model is loading; the fraction is 0 when the loader reports no progress.
    case loading(fraction: Double)
    case waitingForMemory
    /// The dictation guard holds the GPU.
    case pausedForDictation
    /// Another interactive job holds the step (add-ask D5).
    case waitingForTurn
    case prefill
    case writing
}

/// One event of a streaming generation, sent one way to the client's sink (add-ask D4). `sequence` grows by one
/// per event of a request. Service text events carry newly stable suffixes, never a partial UTF-8 sequence.
public struct LLMStreamEvent: Codable, Hashable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case phase(LLMPhase)
        case text(String)
        /// The client emits this at completion if the final decode rewrites the accumulated preview.
        case replaceText(String)
    }

    public var requestID: UUID
    public var sequence: Int
    public var kind: Kind

    public init(requestID: UUID, sequence: Int, kind: Kind) {
        self.requestID = requestID
        self.sequence = sequence
        self.kind = kind
    }
}

/// The resident main model, or a second model beside it or borrowing its slot (D6).
public enum ModelSlot: String, Codable, Hashable, Sendable {
    case main, second
}

/// Who asked for a load: owner loads use 4 threads at userInitiated, background loads 2 at utility (D7).
public enum LoadInitiator: String, Codable, Hashable, Sendable {
    case owner, background
}

/// The `activate` request (D6).
public struct ActivateRequest: Codable, Hashable, Sendable {
    public var spec: ModelSpec
    public var slot: ModelSlot
    public var initiator: LoadInitiator
    /// False records the selection without a load when nothing is resident.
    public var loadNow: Bool

    public init(spec: ModelSpec, slot: ModelSlot = .main, initiator: LoadInitiator = .owner, loadNow: Bool = false) {
        self.spec = spec
        self.slot = slot
        self.initiator = initiator
        self.loadNow = loadNow
    }
}

/// The `activate` reply (D6).
public enum SwitchOutcome: Codable, Hashable, Sendable {
    case ready(loadMilliseconds: Int, beside: Bool)
    /// Recorded, not loaded: it loads on the first request.
    case selected
    case queued(neededBytes: Int64, freeBytes: Int64)
    case refused(LLMServiceError)
}

/// One model the service holds.
public struct LLMResidency: Codable, Hashable, Sendable {
    public enum State: Codable, Hashable, Sendable {
        case loading(fraction: Double)
        case resident(bytes: Int64)
    }

    public var modelID: String
    public var slot: ModelSlot
    public var state: State

    public init(modelID: String, slot: ModelSlot, state: State) {
        self.modelID = modelID
        self.slot = slot
        self.state = state
    }
}

/// Memory pressure levels: `status` reports `normal` or `warning`; `simulatePressure` takes `warning` or
/// `critical` (D10).
public enum LLMPressure: String, Codable, Hashable, Sendable {
    case normal, warning, critical
}

/// Why the service's previous process ended, kept in the service's defaults (D10).
public enum LLMLastExit: String, Codable, Hashable, Sendable {
    case none, memoryPressure, crash
}

/// The `status` reply (D3).
public struct LLMServiceStatus: Codable, Hashable, Sendable {
    public var engine: EngineVersion
    /// `hw.memsize`.
    public var memoryBytes: UInt64
    /// Metal's `recommendedMaxWorkingSetSize`.
    public var workingSetBytes: UInt64
    /// Free plus inactive pages from `host_statistics64`.
    public var freeBytes: Int64
    public var residency: [LLMResidency]
    public var guardHeld: Bool
    public var pressure: LLMPressure
    public var lastExit: LLMLastExit

    public init(
        engine: EngineVersion = .current, memoryBytes: UInt64, workingSetBytes: UInt64, freeBytes: Int64,
        residency: [LLMResidency] = [], guardHeld: Bool = false, pressure: LLMPressure = .normal,
        lastExit: LLMLastExit = .none
    ) {
        self.engine = engine
        self.memoryBytes = memoryBytes
        self.workingSetBytes = workingSetBytes
        self.freeBytes = freeBytes
        self.residency = residency
        self.guardHeld = guardHeld
        self.pressure = pressure
        self.lastExit = lastExit
    }
}

/// Failures the service reports. Reasons are short codes or repository-relative paths, never user text.
public enum LLMServiceError: Error, Codable, Hashable, Sendable {
    case unsupportedRole
    case unsupportedArchitecture(String)
    case malformedSpec
    case quickCheckFailed(String)
    case integrity(String)
    case notEnoughMemory(neededBytes: Int64, freeBytes: Int64)
    case loadFailed(String)
    case cancelled
    /// The model's sanitize step computes a tensor, so it needs an MLX conversion (D7 step 4).
    case needsConversion
    /// The model's chat template teaches no tool calls the service can read (add-agent-tools D2).
    case toolsUnsupported
}

/// The quick check's verdict (D13). `stages` maps a stage name (`B`, `B0`, `C`) to its milliseconds.
public struct QuickCheckResult: Codable, Hashable, Sendable {
    public var passed: Bool
    public var failure: String?
    public var stages: [String: Int]

    public init(passed: Bool, failure: String? = nil, stages: [String: Int] = [:]) {
        self.passed = passed
        self.failure = failure
        self.stages = stages
    }
}

/// One speed check, kept per model, engine and power class (D14).
public struct SpeedMeasurement: Codable, Hashable, Sendable {
    public var modelID: String
    public var engine: EngineVersion
    /// `machdep.cpu.brand_string`, for example "Apple M4 Max".
    public var chip: String
    public var memoryGB: Int
    public var onCharger: Bool
    public var lowPower: Bool
    public var loadSeconds: Double
    public var loadBytesPerSecond: Double
    public var prefillTokPerSec: Double
    public var decodeTokPerSec: Double
    public var spreadPercent: Double
    public var peakBytes: Int64
    public var date: Date

    public init(
        modelID: String, engine: EngineVersion = .current, chip: String, memoryGB: Int, onCharger: Bool,
        lowPower: Bool, loadSeconds: Double, loadBytesPerSecond: Double, prefillTokPerSec: Double,
        decodeTokPerSec: Double, spreadPercent: Double, peakBytes: Int64, date: Date
    ) {
        self.modelID = modelID
        self.engine = engine
        self.chip = chip
        self.memoryGB = memoryGB
        self.onCharger = onCharger
        self.lowPower = lowPower
        self.loadSeconds = loadSeconds
        self.loadBytesPerSecond = loadBytesPerSecond
        self.prefillTokPerSec = prefillTokPerSec
        self.decodeTokPerSec = decodeTokPerSec
        self.spreadPercent = spreadPercent
        self.peakBytes = peakBytes
        self.date = date
    }
}

/// Texts to turn into vectors (add-context-retrieval D8). A query is owner-waiting work; passages are background work.
public struct EmbeddingRequest: Codable, Hashable, Sendable {
    public static let maximumTexts = 64

    public var id: UUID
    public var spec: ModelSpec
    public var texts: [String]
    public var purpose: EmbeddingPurpose
    /// The leading dimensions to keep. The model is trained so that a prefix of its vector is itself a vector.
    public var dimensions: Int

    public init(id: UUID = UUID(), spec: ModelSpec, texts: [String], purpose: EmbeddingPurpose, dimensions: Int) {
        self.id = id
        self.spec = spec
        self.texts = texts
        self.purpose = purpose
        self.dimensions = dimensions
    }
}

/// Unit vectors in the order of the request's texts, as one run of little-endian `Float32`.
public struct EmbeddingReply: Codable, Hashable, Sendable {
    public var values: Data
    public var dimensions: Int

    public init(vectors: [[Float]], dimensions: Int) {
        values = vectors.reduce(into: Data(capacity: vectors.count * dimensions * 4)) { data, vector in
            vector.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        self.dimensions = dimensions
    }

    /// Nil when the bytes are not `count` vectors.
    public func vectors(count: Int) -> [[Float]]? {
        guard dimensions > 0, values.count == count * dimensions * 4 else { return nil }
        let all = [Float](unsafeUninitializedCapacity: count * dimensions) { buffer, used in
            used = values.copyBytes(to: buffer) / 4
        }
        return (0..<count).map { Array(all[($0 * dimensions)..<(($0 + 1) * dimensions)]) }
    }
}

/// A reply that carries a value or the service's error, so an `LLMServiceError` reaches the caller as is.
public enum LLMReply<Value: Codable & Sendable>: Codable, Sendable {
    case value(Value)
    case failure(LLMServiceError)
}

/// The acknowledgement of a call with nothing to return (`unload`), so the caller can wait for it.
public struct LLMAck: Codable, Hashable, Sendable {
    public init() {}
}

/// JSON encoding for the values that cross XPC.
public protocol LLMJSONMessage: Codable {}

extension LLMJSONMessage {
    public func jsonData() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public init(jsonData: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: jsonData)
    }
}

extension LLMRequest: LLMJSONMessage {}
extension ActivateRequest: LLMJSONMessage {}
extension ModelSpec: LLMJSONMessage {}
extension EmbeddingRequest: LLMJSONMessage {}
extension LLMReply: LLMJSONMessage {}
extension LLMStreamEvent: LLMJSONMessage {}

/// The language model service's interface (D3). It inherits `ping`, so the launch diagnostic still works. Every
/// `Data` is JSON; every reply is an `LLMReply` of the named type.
@objc(HaloLLMServiceXPC) public protocol HaloLLMServiceXPC: HaloServiceXPC {
    /// Replies `LLMReply<LLMServiceStatus>`.
    func status(withReply reply: @escaping @Sendable (Data) -> Void)
    /// `request` is an `ActivateRequest`; replies `LLMReply<SwitchOutcome>`.
    func activate(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    /// `request` is an `LLMRequest`; replies `LLMReply<LLMResult>`.
    func generate(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    /// Like `generate`; while it runs, the service sends `LLMStreamEvent`s to the `HaloLLMStreamSinkXPC` the client
    /// exported on this connection (add-ask D4). Replies `LLMReply<LLMResult>` with the full text.
    func generateStreaming(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    /// `request` is an `EmbeddingRequest`; replies `LLMReply<EmbeddingReply>`.
    func embed(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    /// One way. `requestID` is an `LLMRequest.id` or `EmbeddingRequest.id` UUID string.
    func cancel(requestID: String)
    /// One way, ordered by `sequence`; a repeated `held` with the same sequence is the heartbeat (D9).
    /// Model work requires an initial update and waits for preceding updates to be applied on its connection.
    func setDictationGuard(held: Bool, sequence: UInt64)
    /// `spec` is a `ModelSpec`; replies `LLMReply<QuickCheckResult>`.
    func quickCheck(_ spec: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    /// `spec` is a `ModelSpec`; replies `LLMReply<SpeedMeasurement>`.
    func speedCheck(_ spec: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    /// Replies `LLMReply<LLMAck>` after every model is unloaded.
    func unload(withReply reply: @escaping @Sendable (Data) -> Void)
    /// The app removed text from what Ask may read for the `count`th time. Replies `LLMReply<LLMAck>` once nothing read
    /// before it is kept and its memory is freed (speed-up-answers D6).
    func textRemoved(count: Int, withReply reply: @escaping @Sendable (Data) -> Void)
    /// One way. `level` is an `LLMPressure` raw value. Debug only: a Release service logs a code and does nothing
    /// (D18).
    func simulatePressure(level: String)
}

/// The object a client exports on its language model connection to receive stream events (add-ask D4). The
/// service only sends one-way events to it for the duration of a `generateStreaming` call the client made; it never
/// calls a method with a reply. `Sendable` lets the service capture the proxy in a `@Sendable` closure.
@objc(HaloLLMStreamSinkXPC) public protocol HaloLLMStreamSinkXPC: NSObjectProtocol, Sendable {
    /// One way. `event` is an `LLMStreamEvent`.
    func deliver(_ event: Data)
}
