import Foundation
import HaloCore
import Testing

/// Fixture catalog of the tier defaults. Geometry and scores are labelled fixture values chosen for these
/// tests, not lab results; specs come from the registry.
private enum Fixture {
    static let gibibyte = HardwareModelTiers.gibibyte
    static let runDate = Date(timeIntervalSince1970: 1_796_515_200)  // 2026-12-06

    static let geometry4B = ModelGeometry(
        textWeightBytes: 2_367_000_000, decodeBytesPerToken: 3_034_300_695, kvBytesPerToken: 32_768,
        fixedStateBytes: 50_000_000, maxContext: 262_144)
    static let geometry9B = ModelGeometry(
        textWeightBytes: 5_050_000_000, decodeBytesPerToken: 5_970_346_233, kvBytesPerToken: 32_768,
        fixedStateBytes: 60_000_000, maxContext: 262_144)
    static let geometry35B = ModelGeometry(
        textWeightBytes: 19_500_000_000, decodeBytesPerToken: 1_640_000_000, kvBytesPerToken: 20_480,
        fixedStateBytes: 60_000_000, maxContext: 262_144)

    static let geometryCompact = ModelGeometry(
        textWeightBytes: 16_400_000_000, decodeBytesPerToken: 2_350_000_000, kvBytesPerToken: 23_680,
        fixedStateBytes: 60_000_000, maxContext: 262_144)

    static func result(
        _ job: GateJob, reference: Score, harness: Harness = .swiftGate, limits: [String] = [], passed: Bool = true
    ) -> LabResult {
        LabResult(
            job: job, harness: harness, promptVersion: 1, gateVersion: 1, chip: "Apple M4 Max", runDate: runDate,
            build: "Debug SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s", passed: passed, limits: limits,
            deviceProbe: Score(passed: 9, total: 11), referenceSet: reference, referenceSetID: "\(job.rawValue)-ref-1",
            speed: nil)
    }

    static func entry(
        _ spec: ModelSpec, base: String, modelType: String, geometry: ModelGeometry, ask: Score, notes: Score,
        harness: Harness = .swiftGate, limits: [String] = []
    ) -> CatalogEntry {
        CatalogEntry(
            base: base, displayName: spec.name, spec: spec, license: "Apache-2.0", openSource: true,
            modelType: modelType, geometry: geometry,
            results: [
                result(.ask, reference: ask, harness: harness, limits: limits),
                result(.notes, reference: notes, harness: harness, limits: limits),
            ])
    }

    static let qwen4B = entry(
        ModelRegistry.qwen35_4B, base: "Qwen3.5-4B", modelType: "qwen3_5", geometry: geometry4B,
        ask: Score(passed: 14, total: 19), notes: Score(passed: 5, total: 6, f1: 0.75))
    static let qwen9B = entry(
        ModelRegistry.qwen35_9B, base: "Qwen3.5-9B", modelType: "qwen3_5", geometry: geometry9B,
        ask: Score(passed: 16, total: 19), notes: Score(passed: 5, total: 6, f1: 0.83))
    static let qwen4Compact = entry(
        ModelRegistry.qwen4_35BA3B3bit, base: "Qwen4-35B-A3B", modelType: "qwen4_moe", geometry: geometryCompact,
        ask: Score(passed: 18, total: 19), notes: Score(passed: 6, total: 6, f1: 0.9))
    static let qwen4 = entry(
        ModelRegistry.qwen4_35BA3B, base: "Qwen4-35B-A3B", modelType: "qwen4_moe", geometry: geometry35B,
        ask: Score(passed: 18, total: 19), notes: Score(passed: 6, total: 6, f1: 0.9))

    static func catalog(_ entries: [CatalogEntry]) -> ModelCatalog {
        ModelCatalog(
            sequence: 1, generatedAt: runDate, promptVersion: 1, gateVersion: 1,
            selectionRule: "fixture", entries: entries)
    }

    static func bundled() throws -> ModelCatalog {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(
            path: "../../../../App/Resources/ModelCatalog.json")
        return try ModelCatalog.decode(Data(contentsOf: url))
    }

    static let tierDefaults = catalog([qwen4B, qwen9B, qwen4Compact, qwen4])

    /// Memory sizes with a working set of about two thirds below 48 GiB and the measured or 75% figure above.
    static let macs: [(memory: UInt64, workingSet: UInt64, expected: String)] = [
        (16 * gibibyte, 11_453_246_122, HardwareModelTiers.qwen4B),
        (24 * gibibyte, 17_179_869_184, HardwareModelTiers.qwen9B),
        (32 * gibibyte, 22_906_492_245, HardwareModelTiers.qwen9B),
        (48 * gibibyte, 40_201_000_000, HardwareModelTiers.qwen4),
        (64 * gibibyte, 51_539_607_552, HardwareModelTiers.qwen4),
    ]

    static func pick(
        _ catalog: ModelCatalog = tierDefaults, memory: UInt64, workingSet: UInt64, chip: ChipProfile = .m4Max,
        quickChecks: [String: QuickCheckResult] = [:]
    ) -> MainModelPick? {
        CatalogRanking.mainModel(
            catalog: catalog, memoryBytes: memory,
            budgetBytes: LLMBudget.bytes(memoryBytes: memory, workingSetBytes: workingSet), chip: chip,
            quickChecks: quickChecks, speeds: [:])
    }
}

@Suite struct CatalogRankingTests {
    @Test(arguments: Fixture.macs.indices)
    func bestIsTheTierDefault(_ index: Int) {
        let mac = Fixture.macs[index]
        let pick = Fixture.pick(memory: mac.memory, workingSet: mac.workingSet)
        #expect(pick?.best == mac.expected)
        #expect(pick?.slowerThanTarget == false)
        #expect(HardwareModelTiers.recommend(memoryBytes: mac.memory).assistantModelID == mac.expected)
    }

    @Test func alternativesOnTheDevMac() {
        let pick = Fixture.pick(memory: 48 * Fixture.gibibyte, workingSet: 40_201_000_000)
        #expect(pick?.alternatives == [HardwareModelTiers.qwen4Compact, HardwareModelTiers.qwen9B])
        #expect(pick?.moreCount == 1)
    }

    @Test func noBestWithoutABudget() {
        #expect(Fixture.pick(memory: 8 * Fixture.gibibyte, workingSet: 5_726_630_000) == nil)
    }

    @Test func wilsonInterval() {
        let interval = Wilson.interval90(passed: 7, total: 11)
        #expect(abs(interval.lower - 0.39) < 0.01)
        #expect(abs(interval.upper - 0.82) < 0.01)
    }

    @Test func overlappingIntervalsAreTies() {
        let notes = Score(passed: 5, total: 6, f1: 0.83)
        let first = Fixture.entry(
            ModelRegistry.qwen35_9B, base: "A", modelType: "qwen3_5", geometry: Fixture.geometry9B,
            ask: Score(passed: 18, total: 19), notes: notes)
        let second = Fixture.entry(
            ModelRegistry.qwen35_4B, base: "B", modelType: "qwen3_5", geometry: Fixture.geometry4B,
            ask: Score(passed: 17, total: 19), notes: notes)
        let pick = Fixture.pick(
            Fixture.catalog([second, first]), memory: 48 * Fixture.gibibyte, workingSet: 40_201_000_000)
        #expect(pick?.best == HardwareModelTiers.qwen9B)
        #expect(pick?.ties == [HardwareModelTiers.qwen4B])
    }

    @Test func theTierDefaultLeadsATie() {
        // The 9B scores one notes item more, but the intervals overlap, so the 48 GiB tier default (D10) leads.
        let nineB = Fixture.entry(
            ModelRegistry.qwen35_9B, base: "Qwen3.5-9B", modelType: "qwen3_5", geometry: Fixture.geometry9B,
            ask: Score(passed: 19, total: 19), notes: Score(passed: 6, total: 6, f1: 0.923))
        let moe = Fixture.entry(
            ModelRegistry.qwen4_35BA3B, base: "Qwen4-35B-A3B", modelType: "qwen4_moe",
            geometry: Fixture.geometry35B, ask: Score(passed: 19, total: 19),
            notes: Score(passed: 5, total: 6, f1: 0.909))
        let pick = Fixture.pick(
            Fixture.catalog([Fixture.qwen4B, nineB, moe]), memory: 48 * Fixture.gibibyte,
            workingSet: 40_201_000_000)
        #expect(pick?.best == HardwareModelTiers.qwen4)
        #expect(pick?.alternatives == [HardwareModelTiers.qwen9B, HardwareModelTiers.qwen4B])
        #expect(pick?.ties == [HardwareModelTiers.qwen9B])
    }

    @Test func theTierDefaultDoesNotLeadAClearWinner() {
        let nineB = Fixture.entry(
            ModelRegistry.qwen35_9B, base: "Qwen3.5-9B", modelType: "qwen3_5", geometry: Fixture.geometry9B,
            ask: Score(passed: 19, total: 19), notes: Score(passed: 6, total: 6, f1: 0.923))
        let moe = Fixture.entry(
            ModelRegistry.qwen4_35BA3B, base: "Qwen4-35B-A3B", modelType: "qwen4_moe",
            geometry: Fixture.geometry35B, ask: Score(passed: 12, total: 19),
            notes: Score(passed: 5, total: 6, f1: 0.909))
        let pick = Fixture.pick(
            Fixture.catalog([nineB, moe]), memory: 48 * Fixture.gibibyte, workingSet: 40_201_000_000)
        #expect(pick?.best == HardwareModelTiers.qwen9B)
        #expect(pick?.ties == [])
    }

    /// The committed `App/Resources/ModelCatalog.json` (task 10.6) names the D10 default on the dev Mac's tier.
    @Test func theBundledCatalogNamesTheTierDefaultOn48GiB() throws {
        let catalog = try Fixture.bundled()
        #expect(catalog.entries.allSatisfy { !$0.results.isEmpty })
        let pick = Fixture.pick(catalog, memory: 48 * Fixture.gibibyte, workingSet: 40_201_000_000)
        #expect(pick?.best == HardwareModelTiers.qwen4)
        #expect(pick?.slowerThanTarget == false)
    }

    @Test func baseChipFallsBackToTheFastestCleanPass() {
        // On an M1 nothing meets the 6 s Ask turn; the tier default ranks first, but the 4B is faster.
        let pick = Fixture.pick(memory: 32 * Fixture.gibibyte, workingSet: 22_906_492_245, chip: .m1)
        #expect(pick?.best == HardwareModelTiers.qwen4B)
        #expect(pick?.slowerThanTarget == true)
        #expect(pick?.alternatives == [HardwareModelTiers.qwen9B])
    }

    /// update-model-picks D1: a 35B build can fit the budget of a 32 or 36 GB Mac and stays a choice by hand there, also
    /// when the smaller models miss the speed target or fail their quick check.
    @Test(arguments: [ChipProfile.m1, .m2, .m3, .m4, .m5, .m4Max], [UInt64(32), 36])
    func a35BBuildIsNeverOfferedOnA32GigabyteMac(_ chip: ChipProfile, _ gibibytes: UInt64) throws {
        let memory = gibibytes * Fixture.gibibyte
        let workingSet = memory / 3 * 2
        let small = [HardwareModelTiers.qwen4B, HardwareModelTiers.qwen9B]
        let pick = try #require(Fixture.pick(Fixture.bundled(), memory: memory, workingSet: workingSet, chip: chip))
        #expect(Set([pick.best] + pick.alternatives) == Set(small))
        #expect(pick.moreCount >= 1)

        let failed = QuickCheckResult(passed: false, failure: "<think>")
        let none = try Fixture.pick(
            Fixture.bundled(), memory: memory, workingSet: workingSet, chip: chip,
            quickChecks: Dictionary(uniqueKeysWithValues: small.map { ($0, failed) }))
        #expect(none == nil)
    }

    @Test func pythonProxyRowsAreIgnored() {
        let proxy = Fixture.entry(
            ModelRegistry.qwen4_35BA3B, base: "Qwen4-35B-A3B", modelType: "qwen4_moe",
            geometry: Fixture.geometry35B, ask: Score(passed: 19, total: 19), notes: Score(passed: 6, total: 6, f1: 1),
            harness: .pythonProxy)
        let pick = Fixture.pick(
            Fixture.catalog([Fixture.qwen4B, Fixture.qwen9B, proxy]), memory: 48 * Fixture.gibibyte,
            workingSet: 40_201_000_000)
        #expect(pick?.best == HardwareModelTiers.qwen9B)
        #expect(pick?.alternatives == [HardwareModelTiers.qwen4B])
    }

    @Test func cleanPassesRankBeforePassesWithALimit() {
        let limited = Fixture.entry(
            ModelRegistry.qwen4_35BA3B, base: "Qwen4-35B-A3B", modelType: "qwen4_moe",
            geometry: Fixture.geometry35B, ask: Score(passed: 18, total: 19),
            notes: Score(passed: 6, total: 6, f1: 0.9),
            limits: ["decoy in the reference run"])
        let pick = Fixture.pick(
            Fixture.catalog([Fixture.qwen4B, Fixture.qwen9B, limited]), memory: 48 * Fixture.gibibyte,
            workingSet: 40_201_000_000)
        #expect(pick?.best == HardwareModelTiers.qwen9B)
        #expect(pick?.alternatives == [HardwareModelTiers.qwen4B, HardwareModelTiers.qwen4])
    }

    @Test func aFailedQuickCheckIsIneligible() {
        let pick = Fixture.pick(
            memory: 48 * Fixture.gibibyte, workingSet: 40_201_000_000,
            quickChecks: [HardwareModelTiers.qwen4: QuickCheckResult(passed: false, failure: "<think>")])
        #expect(pick?.best == HardwareModelTiers.qwen4Compact)
    }

    @Test func catalogRoundTripsThroughItsCoding() throws {
        let decoded = try ModelCatalog.decode(Fixture.tierDefaults.encoded())
        #expect(decoded == Fixture.tierDefaults)
        #expect(decoded.entries.map(\.architecture) == [.dense, .dense, .moe, .moe])
    }

    // MARK: MainModelSelection

    private static let passed = QuickCheckResult(passed: true)
    private static let failed = QuickCheckResult(passed: false, failure: "<think>")
    private static let pick48 = MainModelPick(
        best: HardwareModelTiers.qwen4, alternatives: [HardwareModelTiers.qwen9B, HardwareModelTiers.qwen4B],
        moreCount: 0, slowerThanTarget: false, ties: [])

    @Test func resolveKeepsAReadySelection() {
        let resolved = MainModelSelection.resolve(
            selected: HardwareModelTiers.qwen4B, installed: [HardwareModelTiers.qwen4B, HardwareModelTiers.qwen4],
            quickChecks: [HardwareModelTiers.qwen4: Self.passed], tierDefault: HardwareModelTiers.qwen4,
            pick: Self.pick48)
        #expect(resolved == HardwareModelTiers.qwen4B)
    }

    @Test func resolveFallsBackToThePassingTierDefault() {
        let resolved = MainModelSelection.resolve(
            selected: HardwareModelTiers.qwen9B, installed: [HardwareModelTiers.qwen4B, HardwareModelTiers.qwen4],
            quickChecks: [HardwareModelTiers.qwen4B: Self.passed, HardwareModelTiers.qwen4: Self.passed],
            tierDefault: HardwareModelTiers.qwen4, pick: Self.pick48)
        #expect(resolved == HardwareModelTiers.qwen4)
    }

    @Test func resolveFallsBackToTheBestPassingInstalledModel() {
        let resolved = MainModelSelection.resolve(
            selected: nil, installed: [HardwareModelTiers.qwen4B, HardwareModelTiers.qwen9B],
            quickChecks: [HardwareModelTiers.qwen4B: Self.passed, HardwareModelTiers.qwen9B: Self.passed],
            tierDefault: HardwareModelTiers.qwen4, pick: Self.pick48)
        #expect(resolved == HardwareModelTiers.qwen9B)
    }

    @Test func resolveGivesNilWithNothingPassing() {
        let resolved = MainModelSelection.resolve(
            selected: nil, installed: [HardwareModelTiers.qwen4B], quickChecks: [:],
            tierDefault: HardwareModelTiers.qwen4, pick: nil)
        #expect(resolved == nil)
    }

    @Test func resolveNeverPicksAFailedModel() {
        let resolved = MainModelSelection.resolve(
            selected: HardwareModelTiers.qwen4, installed: [HardwareModelTiers.qwen4, HardwareModelTiers.qwen4B],
            quickChecks: [HardwareModelTiers.qwen4: Self.failed, HardwareModelTiers.qwen4B: Self.passed],
            tierDefault: HardwareModelTiers.qwen4, pick: Self.pick48)
        #expect(resolved == HardwareModelTiers.qwen4B)

        let none = MainModelSelection.resolve(
            selected: nil, installed: [HardwareModelTiers.qwen4],
            quickChecks: [HardwareModelTiers.qwen4: Self.failed], tierDefault: HardwareModelTiers.qwen4,
            pick: Self.pick48)
        #expect(none == nil)
    }
}
