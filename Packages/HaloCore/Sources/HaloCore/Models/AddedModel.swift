import Foundation

/// Why Halo will not add a model (add-model-browser D4). Typed, never worded: Settings owns the sentences, as it
/// owns every other sentence, so tests can assert them in one place.
public enum ModelReviewRefusal: Error, Equatable, Sendable {
    /// What was typed is not a `publisher/model` name.
    case notARepository
    /// 401, 404, or a redirect where one means the repository was renamed.
    case notFound
    /// 403, private, or gated: Halo does not sign in.
    case needsAccount
    /// No safetensors weights Halo can take, no `tokenizer.json`, or `quantization_config` without `quantization`.
    case notAnMLXModel
    /// The weight index names a file the repository does not have.
    case missingWeights
    /// A `model_type` the engine does not register.
    case unsupportedType(String)
    /// A weight file without a SHA-256, or a malformed file list.
    case unverifiableFiles
    /// `auto_map` in `config.json` or `tokenizer_config.json`.
    case ownCode
    /// No chat template, or one over 64 KB.
    case notForChat
    /// `max_position_embeddings` stated and under `FitEstimator.agentContext`.
    case contextTooSmall
    /// Layer or head counts missing, so the memory need cannot be computed.
    case unknownMemory
    /// Over the memory budget, with both figures.
    case tooLarge(needed: Int64, budget: Int64)
    /// Below 16 GiB, where there is no budget: larger than the smallest model Halo ships.
    case tooLargeForSmallMac
    /// Hugging Face answered 429.
    case rateLimited
    /// Offline is on, or it was turned on while the review ran.
    case offline
    /// Hugging Face could not be reached.
    case unreachable
    /// A reply Halo could not read, including one its bounds refused.
    case unreadable
    /// Halo ships this repository, or it is already added; `id` names the row to point at.
    case alreadyListed(ModelSpec.ID)

    /// The reason in a log line. Never a name: `unsupportedType` leaves its type out, because that is a word the
    /// publisher chose.
    public var code: String {
        switch self {
        case .notARepository: "notARepository"
        case .notFound: "notFound"
        case .needsAccount: "needsAccount"
        case .notAnMLXModel: "notAnMLXModel"
        case .missingWeights: "missingWeights"
        case .unsupportedType: "unsupportedType"
        case .unverifiableFiles: "unverifiableFiles"
        case .ownCode: "ownCode"
        case .notForChat: "notForChat"
        case .contextTooSmall: "contextTooSmall"
        case .unknownMemory: "unknownMemory"
        case .tooLarge: "tooLarge"
        case .tooLargeForSmallMac: "tooLargeForSmallMac"
        case .rateLimited: "rateLimited"
        case .offline: "offline"
        case .unreachable: "unreachable"
        case .unreadable: "unreadable"
        case .alreadyListed: "alreadyListed"
        }
    }
}

/// A language model someone added by name (add-model-browser D2). Kept in `UserDefaults` under `llm.addedModels`,
/// never in the library, so added models are registered before the download queue publishes its state and are
/// listed while the library is locked.
///
/// `geometry` is estimated from the repository's file list and `config.json` before anything large is downloaded,
/// so it is a little larger than the catalog's figure for Halo's own models: it counts tensors the text path
/// skips. `memoryIsUpperBound` marks a model type whose lookup tables the engine reads from the file (D5).
public struct AddedModel: Codable, Hashable, Sendable, Identifiable {
    public let spec: ModelSpec
    /// `model_type` from `config.json`.
    public let modelType: String
    public let geometry: ModelGeometry
    public let isMixtureOfExperts: Bool
    public let memoryIsUpperBound: Bool
    public let addedAt: Date

    public var id: ModelSpec.ID { spec.id }

    /// How a model's memory need compares with what this Mac may give it (D5).
    public enum Fit: Sendable, Equatable, Hashable {
        /// Within the budget.
        case fits
        /// Over the budget, but its lookup tables stay on disk, so the load decides (D5, D8).
        case upperBound
        case tooLarge(needed: Int64, budget: Int64)
        /// Below 16 GiB, where there is no budget.
        case tooLargeForSmallMac

        /// True when Halo offers the download.
        public var allowsDownload: Bool {
            switch self {
            case .fits, .upperBound: true
            case .tooLarge, .tooLargeForSmallMac: false
            }
        }
    }

    public init(
        spec: ModelSpec, modelType: String, geometry: ModelGeometry, isMixtureOfExperts: Bool,
        memoryIsUpperBound: Bool, addedAt: Date
    ) {
        self.spec = spec
        self.modelType = modelType
        self.geometry = geometry
        self.isMixtureOfExperts = isMixtureOfExperts
        self.memoryIsUpperBound = memoryIsUpperBound
        self.addedAt = addedAt
    }

    /// Reads `config.json` and the spec's file list. Throws the D4 refusal a configuration alone can decide: its
    /// own code, a type the engine does not register, a context too small for Ask, quantization stated only in
    /// `quantization_config`, and layer or head counts Halo cannot find.
    public init(spec: ModelSpec, config: Data, addedAt: Date) throws(ModelReviewRefusal) {
        guard Self.isWellFormed(spec) else { throw ModelReviewRefusal.unverifiableFiles }
        guard let facts = ConfigFacts(config) else { throw ModelReviewRefusal.unreadable }
        guard !facts.hasAutoMap else { throw ModelReviewRefusal.ownCode }
        guard let type = facts.modelType, !type.isEmpty else { throw ModelReviewRefusal.unreadable }
        guard SupportedModelTypes.all.contains(type) else { throw ModelReviewRefusal.unsupportedType(type) }
        // Every model mlx-lm converts states `quantization`; `quantization_config` alone is a checkpoint for
        // another runtime (D4).
        guard facts.hasQuantization || !facts.hasQuantizationConfig else { throw ModelReviewRefusal.notAnMLXModel }
        if let context = facts.text.maxPositionEmbeddings, context < FitEstimator.agentContext {
            throw ModelReviewRefusal.contextTooSmall
        }
        let kvBytesPerToken = ConfigGeometry.bytesPerToken(facts.text)
        guard kvBytesPerToken > 0 else { throw ModelReviewRefusal.unknownMemory }
        let weightBytes = Self.weightBytes(spec)
        guard weightBytes > 0 else { throw ModelReviewRefusal.notAnMLXModel }
        let experts =
            [facts.text.numExperts, facts.text.numLocalExperts, facts.text.routedExperts]
            .compactMap { $0 }.max() ?? 0
        let mixture = experts > 1
        self.init(
            spec: spec, modelType: type,
            geometry: ModelGeometry(
                textWeightBytes: weightBytes,
                // The active share of a mixture of experts is unknown before the download, so no speed is shown
                // until the speed check has run (D5).
                decodeBytesPerToken: mixture ? 0 : weightBytes,
                kvBytesPerToken: kvBytesPerToken,
                fixedStateBytes: 0,
                maxContext: max(facts.text.maxPositionEmbeddings ?? 0, 0)),
            isMixtureOfExperts: mixture,
            memoryIsUpperBound: SupportedModelTypes.lookupTablesOnDisk.contains(type),
            addedAt: addedAt)
    }

    /// The memory the model needs at the notes context by the refitted fit formula (D5).
    public var residentBytes: Int64 {
        FitEstimator.resident(geometry: geometry, context: FitEstimator.notesContext)
    }

    // MARK: Trust

    /// More bytes than any model a Mac can hold, and few enough that a full file list cannot overflow a sum.
    static let largestFile: Int64 = 1 << 42
    static let mostFiles = 1_024

    /// Whether every part of the spec is safe to build a path, a request and a sum from. The spec comes from a
    /// stranger's file list or from saved preferences, so a name that leaves the install directory, two names one
    /// Mac volume cannot tell apart, or a size that overflows is refused before anything is downloaded.
    public static func isWellFormed(_ spec: ModelSpec) -> Bool {
        guard HubRepository.isValid(spec.repo), HubRepository.isLowerHex(spec.revision, length: 40),
            spec.id == HubRepository.modelID(repository: spec.repo, revision: spec.revision),
            (1...mostFiles).contains(spec.files.count)
        else { return false }
        var seen: Set<String> = []
        return spec.files.allSatisfy { file in
            (0...largestFile).contains(file.size) && HubRepository.isLowerHex(file.sha256, length: 64)
                && isContained(file.path)
                && seen.insert(file.path.lowercased()).inserted
        }
    }

    /// A relative path with no empty, `.` or `..` part and no character a path or an address gives a meaning to.
    private static func isContained(_ path: String) -> Bool {
        path.utf8.count <= 255
            && path.utf8.allSatisfy { (33...126).contains($0) && !#"\:%?#"#.utf8.contains($0) }
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".."
            }
    }

    /// The records in saved preferences. One that no longer decodes or is not well formed is skipped and the rest
    /// still load, and a repository appears once (D2, D3).
    public static func records(from data: Data) -> [AddedModel] {
        struct Lossy: Decodable {
            let model: AddedModel?
            init(from decoder: any Decoder) throws { model = try? AddedModel(from: decoder) }
        }
        var repositories: Set<String> = []
        return ((try? JSONDecoder().decode([Lossy].self, from: data)) ?? []).compactMap(\.model).filter {
            isWellFormed($0.spec) && $0.hasPlausibleGeometry && repositories.insert($0.spec.repo.lowercased()).inserted
        }
    }

    private var hasPlausibleGeometry: Bool {
        (1...ConfigGeometry.largestBytesPerToken).contains(geometry.kvBytesPerToken) && geometry.fixedStateBytes == 0
            && geometry.maxContext >= 0 && geometry.textWeightBytes == Self.weightBytes(spec)
            && (0...geometry.textWeightBytes).contains(geometry.decodeBytesPerToken)
    }

    /// The memory this Mac would have to give the model just to load it, and the most it can give, when the first is
    /// larger: such a model never runs here, however long its check waits (D8). `neededBytes` is what the service
    /// counted for the files on disk.
    public static func neverFits(neededBytes: Int64, memoryBytes: UInt64, workingSetBytes: UInt64) -> Bool {
        let (total, overflow) = neededBytes.addingReportingOverflow(Admission.margin(memoryBytes: memoryBytes))
        return overflow || total > Int64(clamping: workingSetBytes)
    }

    /// Whether this Mac can give the model that memory (D5). `budgetBytes` is nil below 16 GiB, where there is no
    /// budget and only a model no larger than the smallest one Halo ships is offered.
    public func review(memoryBytes: UInt64, budgetBytes: Int64?) -> Fit {
        guard let budgetBytes else {
            return spec.totalBytes <= ModelRegistry.qwen35_4B.totalBytes ? .fits : .tooLargeForSmallMac
        }
        let needed = residentBytes
        if needed <= budgetBytes { return .fits }
        return memoryIsUpperBound ? .upperBound : .tooLarge(needed: needed, budget: budgetBytes)
    }

    /// The bytes of the safetensors files in the spec. `HaloLoader` merges every one of them, so the review keeps
    /// only the files the weight index names (D4) and this sum is what the loader reads.
    static func weightBytes(_ spec: ModelSpec) -> Int64 {
        spec.files.filter { $0.path.hasSuffix(".safetensors") }.reduce(0) { $0 + $1.size }
    }
}

/// The facts `AddedModel` reads from a `config.json`: which keys are there, and the text part's numbers.
struct ConfigFacts {
    var modelType: String?
    var hasAutoMap: Bool
    var hasQuantization: Bool
    var hasQuantizationConfig: Bool
    var text: ConfigGeometry.Text

    init?(_ data: Data) {
        guard let envelope = try? JSONDecoder.modelConfig().decode(Envelope.self, from: data),
            let text = ConfigGeometry.text(data)
        else { return nil }
        modelType = envelope.modelType
        hasAutoMap = envelope.hasAutoMap
        hasQuantization = envelope.hasQuantization
        hasQuantizationConfig = envelope.hasQuantizationConfig
        self.text = text
    }

    /// Key presence, which `Decodable` alone cannot report. `auto_map` and the quantization keys are read in the
    /// root and in `text_config`, because a converter may write either. `model_type` is read in the root only,
    /// because that is the name the engine's type registry resolves.
    private struct Envelope: Decodable {
        var modelType: String?
        var hasAutoMap = false
        var hasQuantization = false
        var hasQuantizationConfig = false

        enum CodingKeys: String, CodingKey {
            case modelType = "model_type"
            case autoMap = "auto_map"
            case quantization
            case quantizationConfig = "quantization_config"
            case textConfig = "text_config"
        }

        init(from decoder: any Decoder) throws {
            let root = try decoder.container(keyedBy: CodingKeys.self)
            modelType = try? root.decodeIfPresent(String.self, forKey: .modelType)
            hasAutoMap = root.contains(.autoMap)
            hasQuantization = root.contains(.quantization)
            hasQuantizationConfig = root.contains(.quantizationConfig)
            guard let text = try? root.nestedContainer(keyedBy: CodingKeys.self, forKey: .textConfig) else { return }
            hasAutoMap = hasAutoMap || text.contains(.autoMap)
            hasQuantization = hasQuantization || text.contains(.quantization)
            hasQuantizationConfig = hasQuantizationConfig || text.contains(.quantizationConfig)
        }
    }
}
