import Foundation

/// The bundled list of tested language models, `App/Resources/ModelCatalog.json` (add-llm-service D15). Every lab
/// result comes from Halo's Swift gate (`make catalog`); `Scripts/catalog-lint.py` enforces it. Dates are ISO 8601.
public struct ModelCatalog: Codable, Hashable, Sendable {
    public static let schemaVersion = 1
    /// The gate's prompts (`GateRunner` in HaloLLMEngine). A result is comparable only on the same prompt version.
    public static let currentPromptVersion = 1
    /// The gate's fixtures and bars (`Evals/llm-gate/`). Results of another gate version are not comparable.
    public static let currentGateVersion = 1
    /// The ranking rule (D15), written into the catalog header for maintainers.
    public static let selectionRuleText =
        "Main model: eligible entries run on the linked engine, fit the LLM budget at the notes context (40k "
        + "tokens) and pass Ask and notes on Halo's Swift gate plus a passed or pending local quick check. Clean "
        + "passes first, then the notes reference F1, the Ask reference score and smaller memory; overlapping 90% "
        + "Wilson intervals are not distinguishable, and this Mac's tier default leads the entries it ties with. "
        + "Best is the first entry meeting this chip's speed target, else the fastest clean pass, labelled slower "
        + "than Halo's target."

    public var schema: Int
    public var sequence: Int
    public var generatedAt: Date
    public var engine: EngineVersion
    public var promptVersion: Int
    public var gateVersion: Int
    /// The ranking rule in words, for maintainers reading the file.
    public var selectionRule: String
    public var entries: [CatalogEntry]

    public init(
        schema: Int = schemaVersion, sequence: Int, generatedAt: Date, engine: EngineVersion = .current,
        promptVersion: Int, gateVersion: Int, selectionRule: String, entries: [CatalogEntry]
    ) {
        self.schema = schema
        self.sequence = sequence
        self.generatedAt = generatedAt
        self.engine = engine
        self.promptVersion = promptVersion
        self.gateVersion = gateVersion
        self.selectionRule = selectionRule
        self.entries = entries
    }

    public static func decode(_ data: Data) throws -> ModelCatalog {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ModelCatalog.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// One tested model.
public struct CatalogEntry: Codable, Hashable, Sendable {
    /// The base model, for example "Qwen3.5-4B".
    public var base: String
    public var displayName: String
    public var spec: ModelSpec
    public var license: String
    public var openSource: Bool
    /// `config.json` `model_type`, for example `qwen3_5` or `qwen3_5_moe`.
    public var modelType: String
    public var geometry: ModelGeometry
    public var results: [LabResult]

    public init(
        base: String, displayName: String, spec: ModelSpec, license: String, openSource: Bool, modelType: String,
        geometry: ModelGeometry, results: [LabResult]
    ) {
        self.base = base
        self.displayName = displayName
        self.spec = spec
        self.license = license
        self.openSource = openSource
        self.modelType = modelType
        self.geometry = geometry
        self.results = results
    }

    public var architecture: ModelArchitectureClass {
        modelType.hasSuffix("_moe") ? .moe : .dense
    }
}

/// The jobs the gate probes (D15).
public enum GateJob: String, Codable, Hashable, Sendable {
    case ask, notes
}

/// Which harness produced a result. Only `swiftGate` counts; anything else is ignored by the ranking and rejected
/// by the lint.
public enum Harness: String, Codable, Hashable, Sendable {
    case swiftGate, pythonProxy
}

/// A probe score: tasks or planted items passed of the total, and for notes the F1 of recall and precision.
public struct Score: Codable, Hashable, Sendable {
    public var passed: Int
    public var total: Int
    public var f1: Double?

    public init(passed: Int, total: Int, f1: Double? = nil) {
        self.passed = passed
        self.total = total
        self.f1 = f1
    }

    public var fraction: Double { total > 0 ? Double(passed) / Double(total) : 0 }
}

/// One gate run of one job on one chip.
public struct LabResult: Codable, Hashable, Sendable {
    public var job: GateJob
    public var harness: Harness
    public var engine: EngineVersion
    public var promptVersion: Int
    public var gateVersion: Int
    public var chip: String
    public var runDate: Date
    /// The configuration and optimization settings of the build that ran the gate.
    public var build: String
    public var passed: Bool
    /// Named limits of a pass, for example a decoy in the reference run.
    public var limits: [String]
    public var deviceProbe: Score
    public var referenceSet: Score?
    public var referenceSetID: String?
    public var speed: SpeedMeasurement?

    public init(
        job: GateJob, harness: Harness = .swiftGate, engine: EngineVersion = .current, promptVersion: Int,
        gateVersion: Int, chip: String, runDate: Date, build: String, passed: Bool, limits: [String] = [],
        deviceProbe: Score, referenceSet: Score?, referenceSetID: String?, speed: SpeedMeasurement?
    ) {
        self.job = job
        self.harness = harness
        self.engine = engine
        self.promptVersion = promptVersion
        self.gateVersion = gateVersion
        self.chip = chip
        self.runDate = runDate
        self.build = build
        self.passed = passed
        self.limits = limits
        self.deviceProbe = deviceProbe
        self.referenceSet = referenceSet
        self.referenceSetID = referenceSetID
        self.speed = speed
    }
}

/// The 90% Wilson score interval, used to mark entries Halo's tests cannot tell apart.
public enum Wilson {
    public static let z90 = 1.6448536269514722

    public static func interval90(passed: Int, total: Int) -> (lower: Double, upper: Double) {
        guard total > 0 else { return (0, 1) }
        let n = Double(total)
        let p = Double(passed) / n
        let z2 = z90 * z90
        let denominator = 1 + z2 / n
        let center = (p + z2 / (2 * n)) / denominator
        let half = z90 * ((p * (1 - p) / n + z2 / (4 * n * n)).squareRoot()) / denominator
        return (max(0, center - half), min(1, center + half))
    }

    static func overlap(_ a: Score, _ b: Score) -> Bool {
        let first = interval90(passed: a.passed, total: a.total)
        let second = interval90(passed: b.passed, total: b.total)
        return first.lower <= second.upper && second.lower <= first.upper
    }
}

/// Halo's pick of a main model for this Mac (D15, D16).
public struct MainModelPick: Hashable, Sendable {
    /// The model id of Best for this Mac.
    public var best: String
    /// Up to two further eligible entries, in ranking order. Like Best, never a 35B model on a Mac with 32 to
    /// under 48 GB.
    public var alternatives: [String]
    /// Eligible entries beyond Best and the alternatives ("N more fit this Mac").
    public var moreCount: Int
    /// No eligible entry meets this chip's speed target; Best is the fastest clean pass.
    public var slowerThanTarget: Bool
    /// Eligible entries whose 90% Wilson intervals overlap Best's on both reference sets.
    public var ties: [String]

    public init(best: String, alternatives: [String], moreCount: Int, slowerThanTarget: Bool, ties: [String]) {
        self.best = best
        self.alternatives = alternatives
        self.moreCount = moreCount
        self.slowerThanTarget = slowerThanTarget
        self.ties = ties
    }
}

/// The one ranking rule for the Main model job (D15).
public enum CatalogRanking {
    /// An Ask turn: a 2,000-token prompt and a 100-token reply, under 6 s.
    public static let askTurnReplyTokens = 100
    public static let askTurnTargetSeconds = 6.0
    /// Notes after stop: the 2,000-token tail of a prefilled meeting and a 400-token notes reply, within 10 s on
    /// Max-class chips and 60 s elsewhere.
    public static let notesReplyTokens = 400
    public static let notesTargetSecondsMaxClass = 10.0
    public static let notesTargetSeconds = 60.0

    private struct Ranked {
        var entry: CatalogEntry
        var clean: Bool
        var notesF1: Double
        var askReference: Double
        var memory: Int64
        var rates: SpeedEstimate
        var ask: LabResult
        var notes: LabResult
    }

    /// Nil when nothing is eligible: below 16 GiB (no budget), with no lab results on this engine, or when nothing
    /// fits. `quickChecks` and `speeds` are this Mac's results by model id; a missing quick check is pending, which
    /// still qualifies ("quick check runs before first use"), and a failed one does not.
    public static func mainModel(
        catalog: ModelCatalog, memoryBytes: UInt64, budgetBytes: Int64?, chip: ChipProfile,
        quickChecks: [String: QuickCheckResult], speeds: [String: SpeedMeasurement]
    ) -> MainModelPick? {
        guard memoryBytes >= 16 * HardwareModelTiers.gibibyte, let budgetBytes else { return nil }
        let eligible = catalog.entries.compactMap { entry -> Ranked? in
            guard quickChecks[entry.spec.id]?.passed != false,
                let ask = qualifiedResult(entry, .ask), let notes = qualifiedResult(entry, .notes)
            else { return nil }
            let memory = notesMemory(entry)
            guard memory <= budgetBytes else { return nil }
            let rates = SpeedEstimator.rates(
                model: entry.spec.id, geometry: entry.geometry, architecture: entry.architecture, chip: chip,
                measured: speeds[entry.spec.id], lab: ask.speed ?? notes.speed)
            return Ranked(
                entry: entry, clean: ask.limits.isEmpty && notes.limits.isEmpty,
                notesF1: notes.referenceSet?.f1 ?? 0, askReference: ask.referenceSet?.fraction ?? 0, memory: memory,
                rates: rates, ask: ask, notes: notes)
        }
        let tierDefault = HardwareModelTiers.recommend(memoryBytes: memoryBytes).assistantModelID
        let offered = eligible.filter { isOffered($0.entry, memoryBytes: memoryBytes, budgetBytes: budgetBytes) }
        var ordered = offered.sorted(by: rankedBefore)
        guard let leader = ordered.first else { return nil }
        // Within a tie Halo's tests cannot order the entries, so this Mac's tier default (D10) leads.
        if let index = ordered.firstIndex(where: { $0.entry.spec.id == tierDefault }), index > 0,
            ordered[index].clean == leader.clean, tied(ordered[index], leader)
        {
            ordered.insert(ordered.remove(at: index), at: 0)
        }

        let best: Ranked
        let slower: Bool
        if let fast = ordered.first(where: { meetsTarget($0.rates, chip: chip) }) {
            best = fast
            slower = false
        } else {
            let clean = ordered.filter(\.clean)
            let pool = clean.isEmpty ? ordered : clean
            best = pool.min { $0.rates.secondsPerAnswer < $1.rates.secondsPerAnswer } ?? ordered[0]
            slower = true
        }
        let others = ordered.filter { $0.entry.spec.id != best.entry.spec.id }
        let alternatives = others.prefix(2).map(\.entry.spec.id)
        let ties = others.filter { tied($0, best) }.map(\.entry.spec.id)
        return MainModelPick(
            best: best.entry.spec.id, alternatives: alternatives,
            moreCount: eligible.count - 1 - alternatives.count,
            slowerThanTarget: slower, ties: ties)
    }

    private static func notesMemory(_ entry: CatalogEntry) -> Int64 {
        FitEstimator.resident(geometry: entry.geometry, context: FitEstimator.notesContext)
    }

    /// Whether the entry fits this Mac's budget and Halo offers it there. A 35B build (the MoE models) can fit the
    /// 32 GB tier's budget but has not run on such a Mac, so it is counted and not offered (update-model-picks D1).
    public static func isOffered(_ entry: CatalogEntry, memoryBytes: UInt64, budgetBytes: Int64) -> Bool {
        notesMemory(entry) <= budgetBytes
            && (HardwareModelTiers.recommend(memoryBytes: memoryBytes).tier != .gigabytes32
                || entry.architecture != .moe)
    }

    /// A passing Swift-gate result for `job` on the linked engine.
    private static func qualifiedResult(_ entry: CatalogEntry, _ job: GateJob) -> LabResult? {
        entry.results.first { $0.job == job && $0.harness == .swiftGate && $0.engine == .current && $0.passed }
    }

    /// Clean passes first, then notes reference F1, Ask reference score and smaller memory. `mainModel` then moves
    /// the tier default ahead when it ties with the first entry.
    private static func rankedBefore(_ a: Ranked, _ b: Ranked) -> Bool {
        if a.clean != b.clean { return a.clean }
        if a.notesF1 != b.notesF1 { return a.notesF1 > b.notesF1 }
        if a.askReference != b.askReference { return a.askReference > b.askReference }
        if a.memory != b.memory { return a.memory < b.memory }
        return a.entry.spec.id < b.entry.spec.id
    }

    private static func meetsTarget(_ rates: SpeedEstimate, chip: ChipProfile) -> Bool {
        let prompt = SpeedEstimator.answerPromptTokens
        let ask = rates.seconds(promptTokens: prompt, answerTokens: askTurnReplyTokens)
        let notes = rates.seconds(promptTokens: prompt, answerTokens: notesReplyTokens)
        return ask < askTurnTargetSeconds
            && notes <= (chip.maxClass ? notesTargetSecondsMaxClass : notesTargetSeconds)
    }

    private static func tied(_ entry: Ranked, _ best: Ranked) -> Bool {
        guard let askA = entry.ask.referenceSet, let askB = best.ask.referenceSet,
            let notesA = entry.notes.referenceSet, let notesB = best.notes.referenceSet
        else { return false }
        return Wilson.overlap(askA, askB) && Wilson.overlap(notesA, notesB)
    }
}

/// The main-model fallback rule (D16), applied whenever the selected main model is not installed and ready.
public enum MainModelSelection {
    /// Keeps `selected` when it is installed and has not failed its quick check; else the tier default when it is
    /// installed and passed; else the best installed model that passed (ranking order, then `installed` order);
    /// else nil. A model whose quick check failed is never picked. `installed` lists installed, ready model ids.
    public static func resolve(
        selected: String?, installed: [String], quickChecks: [String: QuickCheckResult], tierDefault: String,
        pick: MainModelPick?
    ) -> String? {
        let ready = Set(installed)
        if let selected, ready.contains(selected), quickChecks[selected]?.passed != false {
            return selected
        }
        let passed = { (id: String) in quickChecks[id]?.passed == true }
        if ready.contains(tierDefault), passed(tierDefault) {
            return tierDefault
        }
        let ranked = pick.map { [$0.best] + $0.alternatives } ?? []
        let order = ranked.filter(ready.contains) + installed.filter { !ranked.contains($0) }
        return order.first(where: passed)
    }
}
