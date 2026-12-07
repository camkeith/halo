import FluidAudio
import Foundation
import HaloCore

/// The live word-boosting backend (add-personalization D6): Parakeet CTC 110M through FluidAudio, the encoder on the
/// CPU and Neural Engine and the mel front end on the CPU (`CtcModels.loadDirect`'s own configurations; never `.all`,
/// never the GPU). The only file that calls FluidAudio's boosting API. `WordBoosting` verifies the install directory
/// before `load(from:)` runs.
public struct CtcBoostBackend: BoostBackend {
    /// The synthesis values (2.2 step 3, 4.5): `cbw 1, minSimilarity 0.6`, not the library's recall-first defaults.
    public static let thresholds = VocabularyBoostingSession.Thresholds(cbw: 1, minSimilarity: 0.6)

    public init() {}

    public func load(from directory: URL) async throws -> any BoostModel {
        let models = try await CtcModels.loadDirect(from: directory, variant: .ctc110m)
        let tokenizer = try await CtcTokenizer.load(from: directory)
        return CtcBoostModel(models: models, tokenizer: tokenizer)
    }
}

/// The loaded CTC models and one cached tokenizer, which pre-tokenizes each session's terms.
final class CtcBoostModel: BoostModel {
    private let models: CtcModels
    private let tokenizer: CtcTokenizer

    init(models: CtcModels, tokenizer: CtcTokenizer) {
        self.models = models
        self.tokenizer = tokenizer
    }

    /// Nil when no term tokenizes (the app never sends one whose ASCII fold is empty, so this should not happen).
    func makeSession(terms: [BoostTerm], thresholds: VocabularyBoostingSession.Thresholds) async throws
        -> (any BoostSession)?
    {
        let vocabularyTerms = terms.compactMap { term -> CustomVocabularyTerm? in
            let ids = tokenizer.encode(term.text)
            guard !ids.isEmpty else { return nil }
            return CustomVocabularyTerm(
                text: term.text, aliases: term.aliases.isEmpty ? nil : term.aliases, ctcTokenIds: ids)
        }
        guard !vocabularyTerms.isEmpty else { return nil }
        let vocabulary = CustomVocabularyContext(terms: vocabularyTerms)
        let session = try await VocabularyBoostingSession(
            vocabulary: vocabulary, ctcModels: models, thresholds: thresholds)
        return CtcBoostSession(session: session, models: models)
    }
}

/// One dictation's `VocabularyBoostingSession`.
struct CtcBoostSession: BoostSession {
    let session: VocabularyBoostingSession
    let models: CtcModels

    var termCount: Int { session.vocabulary.terms.count }

    func rescore(text: String, tokenTimings: [TokenTiming], audioSamples: [Float]) async -> BoostRescore? {
        guard
            let output = await session.rescore(text: text, tokenTimings: tokenTimings, audioSamples: audioSamples),
            output.wasModified
        else { return nil }
        return BoostRescore(text: output.text, replacements: Self.replacements(output.replacements))
    }

    func configure(_ manager: SlidingWindowAsrManager) async throws {
        try await manager.configureVocabularyBoosting(
            vocabulary: session.vocabulary, ctcModels: models, thresholds: session.thresholds)
    }

    /// The replacements FluidAudio made: those with `shouldReplace` and a replacement word.
    static func replacements(_ results: [VocabularyRescorer.RescoringResult]) -> [BoostReplacement] {
        results.compactMap { result in
            guard result.shouldReplace, let word = result.replacementWord else { return nil }
            return BoostReplacement(original: result.originalWord, replacement: word)
        }
    }
}
