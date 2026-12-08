import FluidAudio
import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// The boosting model's load policy and session builds, with a fake backend (add-personalization D6).
@Suite(.timeLimit(.minutes(1))) struct CtcBoostBackendTests {
    let store: FakeStore

    init() throws {
        store = try FakeStore()
    }

    private func makeBoosting(_ backend: FakeBoostBackend) -> WordBoosting {
        WordBoosting(backend: backend, spec: store.boostSpec, root: store.root)
    }

    @Test func thresholdsAreTheSynthesisValues() {
        #expect(CtcBoostBackend.thresholds.cbw == 1)
        #expect(CtcBoostBackend.thresholds.minSimilarity == 0.6)
        #expect(CtcBoostBackend.thresholds == VocabularyBoostingSession.Thresholds(cbw: 1, minSimilarity: 0.6))
    }

    @Test func notInstalledGivesNotInstalledAndLoadsNothing() async {
        defer { store.remove() }
        let backend = FakeBoostBackend()
        let boosting = makeBoosting(backend)
        await boosting.request(enabled: true).value
        #expect(await boosting.state == .notInstalled)
        #expect(backend.loads.withLock { $0.isEmpty })
        #expect(await boosting.makeSession(terms: [BoostTerm(text: "siobhan")]) == nil)
    }

    @Test func verificationFailureGivesFailedAndLoadsNothing() async throws {
        defer { store.remove() }
        try store.installBoost(corrupt: true)
        let backend = FakeBoostBackend()
        let boosting = makeBoosting(backend)
        await boosting.request(enabled: true).value
        guard case .failed(let description) = await boosting.state else {
            Issue.record("expected failed, got \(await boosting.state)")
            return
        }
        #expect(description.contains("vocab.json"))
        #expect(backend.loads.withLock { $0.isEmpty })
    }

    @Test func loadFailureGivesFailed() async throws {
        defer { store.remove() }
        try store.installBoost()
        let boosting = makeBoosting(FakeBoostBackend(failing: true))
        await boosting.request(enabled: true).value
        guard case .failed = await boosting.state else {
            Issue.record("expected failed")
            return
        }
    }

    @Test func goodInstallLoadsOnceAndBuildsWithTheSynthesisThresholds() async throws {
        defer { store.remove() }
        try store.installBoost()
        let model = FakeBoostModel()
        let backend = FakeBoostBackend(makeModel: { model })
        let boosting = makeBoosting(backend)
        await boosting.request(enabled: true).value
        await boosting.request(enabled: true).value
        #expect(await boosting.state == .ready)
        #expect(backend.loads.withLock { $0 } == [store.boostDirectory])

        let terms = [BoostTerm(text: "siobhan", aliases: ["shivon"]), BoostTerm(text: "pgvector")]
        let session = await boosting.makeSession(terms: terms)
        #expect(session != nil)
        let build = try #require(model.builds.withLock { $0.first })
        #expect(build.terms == terms)
        #expect(build.thresholds.cbw == 1)
        #expect(build.thresholds.minSimilarity == 0.6)
    }

    @Test func disableReleasesTheModel() async throws {
        defer { store.remove() }
        try store.installBoost()
        let backend = FakeBoostBackend()
        let boosting = makeBoosting(backend)
        await boosting.request(enabled: true).value
        #expect(await boosting.state == .ready)
        #expect(backend.lastLoaded.model != nil)

        await boosting.request(enabled: false).value
        #expect(await boosting.state == .notInstalled)
        #expect(backend.lastLoaded.model == nil)
        #expect(await boosting.makeSession(terms: [BoostTerm(text: "siobhan")]) == nil)

        await boosting.request(enabled: true).value
        #expect(await boosting.state == .ready)
        #expect(backend.loads.withLock { $0.count } == 2)
    }

    @Test func modelInstalledLaterLoadsOnTheNextRequest() async throws {
        defer { store.remove() }
        let boosting = makeBoosting(FakeBoostBackend())
        await boosting.request(enabled: true).value
        #expect(await boosting.state == .notInstalled)
        try store.installBoost()
        await boosting.request(enabled: true).value
        #expect(await boosting.state == .ready)
    }

    @Test func appliedReplacementsAreThoseFluidAudioMade() throws {
        let results = try Self.rescoringResults([
            ("neve whether", "bellwether", true), ("sentry", "Sentry", false), ("owen", nil, true),
        ])
        #expect(
            CtcBoostSession.replacements(results) == [
                BoostReplacement(original: "neve whether", replacement: "bellwether")
            ])
    }

    /// `RescoringResult`'s memberwise init is internal to FluidAudio; it is `Codable`, so tests decode it.
    static func rescoringResults(
        _ rows: [(original: String, replacement: String?, replace: Bool)]
    ) throws -> [VocabularyRescorer.RescoringResult] {
        let objects: [[String: Any]] = rows.map { row in
            var object: [String: Any] = [
                "originalWord": row.original, "originalScore": -3.0, "shouldReplace": row.replace, "reason": "test",
            ]
            if let replacement = row.replacement {
                object["replacementWord"] = replacement
                object["replacementScore"] = -1.0
            }
            return object
        }
        let data = try JSONSerialization.data(withJSONObject: objects)
        return try JSONDecoder().decode([VocabularyRescorer.RescoringResult].self, from: data)
    }
}
