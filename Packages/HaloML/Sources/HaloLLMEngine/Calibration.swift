import Foundation
import HaloCore

/// The per-chip seed for background step sizing (add-llm-service D8). After a model's first load on an engine
/// version, a discarded warm-up, then a 512-token prefill and a 32-token decode measure this Mac; the prefill's
/// milliseconds per token seed `StepSizer`. Seeds live in the service's own defaults, keyed by model, revision and
/// engine version, so a new engine measures again.
public struct Calibration: Sendable {
    public struct Seed: Codable, Equatable, Sendable {
        public var prefillMsPerToken: Double
        public var decodeMsPerToken: Double
    }

    public static let prefillTokens = 512
    public static let decodeTokens = 32
    static let warmUpTokens = 16

    public let store: ServiceDefaults
    public let engine: EngineVersion

    public init(defaults: ServiceDefaults, engine: EngineVersion = .current) {
        self.store = defaults
        self.engine = engine
    }

    private var defaults: UserDefaults { store.defaults }

    func key(_ spec: ModelSpec) -> String {
        "llm.calibration.\(spec.id)@\(spec.revision).\(engine.mlxSwift)-\(engine.mlxSwiftLM)"
    }

    public func seed(for spec: ModelSpec) -> Seed? {
        guard let data = defaults.data(forKey: key(spec)) else { return nil }
        return try? JSONDecoder().decode(Seed.self, from: data)
    }

    /// The stored seed, or a new measurement stored for the next load. `makeRunner` gives a fresh cache each time;
    /// `prompt` must hold at least 512 tokens. `pause` runs before every step and returns once the dictation guard
    /// is open (D9), or throws to stop the measurement; time spent in it is not measured.
    public func seed(
        for spec: ModelSpec, makeRunner: () throws -> any StepRunner, prompt: [Int],
        now: @Sendable () -> ContinuousClock.Instant = { .now }, pause: () async throws -> Void = {},
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Seed {
        if let stored = seed(for: spec) { return stored }
        // Warm-up: compiles kernels and touches the weights; its timing is discarded.
        let warmUp = try makeRunner()
        try await pause()
        if try warmUp.prepare(prompt.prefix(Self.warmUpTokens)) { try await pause() }
        try warmUp.prefill(prompt.prefix(Self.warmUpTokens))
        try await pause()
        _ = try warmUp.decode(after: prompt[Self.warmUpTokens])

        let runner = try makeRunner()
        try await pause()
        if try runner.prepare(prompt.prefix(Self.prefillTokens)) { try await pause() }
        let prefillStart = now()
        try runner.prefill(prompt.prefix(Self.prefillTokens))
        let prefill = (now() - prefillStart).seconds * 1_000 / Double(Self.prefillTokens)
        var token = prompt[Self.prefillTokens - 1]
        var decodeTime: Duration = .zero
        for _ in 0..<Self.decodeTokens {
            try await pause()
            let stepStart = now()
            token = try runner.decode(after: token)
            decodeTime += now() - stepStart
        }
        let decode = decodeTime.seconds * 1_000 / Double(Self.decodeTokens)

        let seed = Seed(prefillMsPerToken: prefill, decodeMsPerToken: decode)
        defaults.set(try? JSONEncoder().encode(seed), forKey: key(spec))
        HaloLog.llm.notice(
            "llm calibrated model=\(spec.id, privacy: .public) prefillMsPerToken=\(prefill, privacy: .public) decodeMsPerToken=\(decode, privacy: .public)"
        )
        return seed
    }
}

/// The service's own `UserDefaults` (D17), shareable across tasks: `UserDefaults` is documented as thread-safe.
public struct ServiceDefaults: @unchecked Sendable {
    public let defaults: UserDefaults

    public init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }
}
