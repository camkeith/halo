import AVFoundation
import FluidAudio
import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// Stage 1 of the term-recall harness (add-personalization D20, add-dictionary-recall-bench D4). Opt-in only:
/// `TEST_RUNNER_HALO_MODEL_TESTS=1 make test`, after `make personalization-eval-data`. Transcribes each prepared clip
/// with the installed Ultra, rescores the pass with CTC boosting at Halo's `cbw 1, minSimilarity 0.6` and at
/// `cbw 0, minSimilarity 0.7` (each clip's call list as the vocabulary, built as the app builds it), and, when the
/// 1,000-term dictionary is built, once more for the cold and the warm use history of that dictionary. It writes
/// `build/eval/personalization-hypotheses.json` and the run's `build/eval/personalization-run.json`.
/// Reads prepared local files and the installed store only: no network, no download, nothing written in the store.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"), .serialized)
struct PersonalizationRecallTests {
    /// Under `xcodebuild test` the working directory is not the repository, so the root comes from this file.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let split = ProcessInfo.processInfo.environment["HALO_EARNINGS_SPLIT"] ?? "dev"
    static let data = root.appending(path: "build/eval/earnings22-\(split)")
    static let output = root.appending(path: "build/eval/personalization-hypotheses.json")
    static let runOutput = root.appending(path: "build/eval/personalization-run.json")
    static let dictionaryURL = data.appending(path: "dictionary.json")
    static let ctcDirectory = ModelStoreLocation.installDirectory(
        for: HaloCore.ModelRegistry.parakeetCtc110m, root: ModelStoreLocation.defaultRoot())

    static let halo = VocabularyBoostingSession.Thresholds(cbw: 1, minSimilarity: 0.6)
    static let strict = VocabularyBoostingSession.Thresholds(cbw: 0, minSimilarity: 0.7)

    struct Case: Decodable {
        let id: Int
        let audio: String
        let keywords: [String]
    }

    struct Hypothesis: Encodable {
        let id: Int
        let ultra: String
        let ctcCbw1: String
        let ctcCbw0: String
        let buildMillisecondsCbw1: Double
        let buildMillisecondsCbw0: Double
        /// The 1,000-term dictionary rows (add-dictionary-recall-bench D2); nil when it is not built.
        let ctcCold: String?
        let ctcWarm: String?
        let coldTerms: Int?
        let warmTerms: Int?
    }

    /// The 1,000-term dictionary `Evals/personalization/dictionary.py build` writes (D1). `kinds` is one character
    /// per term: `n` for a name of the split's keyword lists, `d` for a drawn distractor.
    struct Dictionary1000: Decodable {
        let size: Int
        let names: Int
        let drawn: Int
        let digest: String
        let seed: Int
        let dataset: String
        let revision: String
        let kinds: String
        let terms: [String]
    }

    static var casesPresent: Bool {
        FileManager.default.fileExists(atPath: data.appending(path: "cases.json").path)
    }

    static var ctcInstalled: Bool {
        FileManager.default.fileExists(atPath: ctcDirectory.path)
    }

    @Test(
        .enabled("no prepared clips: run make personalization-eval-data", { Self.casesPresent }),
        .enabled("Parakeet CTC 110M is not installed", { Self.ctcInstalled }))
    func hypotheses() async throws {
        let cases = try JSONDecoder().decode(
            [Case].self, from: Data(contentsOf: Self.data.appending(path: "cases.json")))
        let preparation = await RealModelTests.prepareTimed(HaloCore.ModelRegistry.parakeetUltra, .ultra)
        let runner = try RealModelTests.runner(preparation, .ultra)
        try ModelVerifier.verify(HaloCore.ModelRegistry.parakeetCtc110m, in: Self.ctcDirectory)
        let model = try await CtcBoostBackend().load(from: Self.ctcDirectory)

        let dictionary = Self.dictionary()
        let saved = dictionary.map { Self.entries(for: $0) } ?? []
        // The cold vocabulary does not depend on the clip: nothing is starred or used, so it is the stored order's
        // first boostable terms, once for the whole run.
        let coldTerms = saved.isEmpty ? [] : BoostVocabulary.make(glossary: Glossary(entries: saved), language: .en)
        #expect(saved.isEmpty || !coldTerms.isEmpty)
        #expect(coldTerms.count <= BoostVocabulary.maximumTerms)
        let loadStart = AsrBenchTests.loadAverage()

        var hypotheses: [Hypothesis] = []
        for item in cases {
            let samples = try Self.samples(Self.data.appending(path: item.audio))
            let pass = try await runner.transcribe(samples, language: .en)
            let glossary = Glossary(entries: item.keywords.map { GlossaryEntry(canonical: $0) })
            let terms = BoostVocabulary.make(glossary: glossary, language: .en)
            let (cbw1, cbw1Build) = try await Self.rescore(pass, samples, terms, model, Self.halo)
            let (cbw0, cbw0Build) = try await Self.rescore(pass, samples, terms, model, Self.strict)
            var cold: String?
            var warm: String?
            var warmTerms: [BoostTerm] = []
            if !saved.isEmpty {
                warmTerms = BoostVocabulary.make(
                    glossary: Glossary(entries: Self.used(saved, by: item.keywords)), language: .en)
                #expect(warmTerms.count <= BoostVocabulary.maximumTerms)
                cold = try await Self.rescore(pass, samples, coldTerms, model, Self.halo).0
                warm = try await Self.rescore(pass, samples, warmTerms, model, Self.halo).0
            }
            hypotheses.append(
                Hypothesis(
                    id: item.id, ultra: pass.text, ctcCbw1: cbw1, ctcCbw0: cbw0,
                    buildMillisecondsCbw1: cbw1Build, buildMillisecondsCbw0: cbw0Build,
                    ctcCold: cold, ctcWarm: warm,
                    coldTerms: cold == nil ? nil : coldTerms.count, warmTerms: warm == nil ? nil : warmTerms.count))
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(hypotheses).write(to: Self.output, options: .atomic)
        try Self.writeRun(clips: cases.count, dictionary: dictionary, loadStart: loadStart)
        #expect(hypotheses.count == cases.count)
        #expect(hypotheses.allSatisfy { !$0.ultra.isEmpty })
        print(
            "PersonalizationRecallTests: \(hypotheses.count) clips written"
                + (saved.isEmpty ? " (no 1,000-term dictionary built)" : ", with the cold and warm 1,000-term rows"))
    }

    // MARK: The 1,000-term dictionary (add-dictionary-recall-bench D1, D2)

    /// The built dictionary, or nil when `dictionary.py build` has not written it for this split.
    static func dictionary() -> Dictionary1000? {
        guard let data = try? Data(contentsOf: dictionaryURL),
            let drawing = try? JSONDecoder().decode(Dictionary1000.self, from: data),
            drawing.terms.count == drawing.size
        else { return nil }
        return drawing
    }

    /// The saved dictionary as glossary entries in its stored order: the cold use history (nothing starred, nothing
    /// used), so `BoostVocabulary.make` sends the first 50 that it can boost.
    static func entries(for drawing: Dictionary1000) -> [GlossaryEntry] {
        drawing.terms.map { GlossaryEntry(canonical: $0) }
    }

    /// The warm use history: the clip's own call keywords used most recently, newest first, the rest never used.
    static func used(_ saved: [GlossaryEntry], by keywords: [String]) -> [GlossaryEntry] {
        let newest = Date(timeIntervalSince1970: 1_800_000_000)
        let when = Dictionary(
            keywords.enumerated().map {
                (TermFold.key($0.element), newest.addingTimeInterval(Double(-$0.offset) * 60))
            }, uniquingKeysWith: { first, _ in first })
        return saved.map { entry in
            guard let date = when[entry.key] else { return entry }
            return GlossaryEntry(
                canonical: entry.canonical, source: entry.source, starred: entry.starred, lastUsed: date,
                aliases: entry.aliases)
        }
    }

    /// The run's Mac, power, loads, model pins and dictionary, which stage 2 copies into its report so
    /// `bench.py publish --terms` can record where a published figure comes from.
    static func writeRun(clips: Int, dictionary: Dictionary1000?, loadStart: [Decimal]) throws {
        var run: [String: Any] = [
            "split": split, "clips": clips, "measured": String(Date().formatted(.iso8601).prefix(10)),
            "mac": AsrBenchTests.macIdentity(), "power": AsrBenchTests.powerSource(),
            "loadStart": loadStart, "loadEnd": AsrBenchTests.loadAverage(),
            "models": [
                "speech": [
                    "repo": HaloCore.ModelRegistry.parakeetUltra.repo,
                    "revision": HaloCore.ModelRegistry.parakeetUltra.revision,
                ],
                "boost": [
                    "repo": HaloCore.ModelRegistry.parakeetCtc110m.repo,
                    "revision": HaloCore.ModelRegistry.parakeetCtc110m.revision,
                ],
            ],
        ]
        if let dictionary {
            let drawing: [String: Any] = [
                "size": dictionary.size, "names": dictionary.names, "drawn": dictionary.drawn,
                "digest": dictionary.digest, "seed": dictionary.seed, "dataset": dictionary.dataset,
                "revision": dictionary.revision,
            ]
            run["dictionary"] = drawing
        }
        let json = try JSONSerialization.data(withJSONObject: run, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: runOutput, options: .atomic)
    }

    /// One speaker's dictionary in one clip with the spellings learned from that speaker's other clips
    /// (add-word-calibration D16), written by `PersonalizationCalibrationTests.learn`.
    struct Calibrated: Decodable {
        let id: Int
        let speaker: Int
        let keywords: [String]
        let spellings: [String: [String]]
    }

    struct CalibratedHypothesis: Encodable {
        let id: Int
        let speaker: Int
        let ctcCbw1: String
    }

    static let calibrated = root.appending(path: "build/eval/calibration-spellings.json")
    static let calibratedOutput = root.appending(path: "build/eval/calibration-hypotheses.json")

    /// The same pass with the learned spellings in the boost vocabulary, as a dictation would send them.
    @Test(
        .enabled(
            "no learned spellings: run PersonalizationCalibrationTests learn first",
            { FileManager.default.fileExists(atPath: Self.calibrated.path) }),
        .enabled("Parakeet CTC 110M is not installed", { Self.ctcInstalled }))
    func calibratedHypotheses() async throws {
        let items = try JSONDecoder().decode([Calibrated].self, from: Data(contentsOf: Self.calibrated))
        let preparation = await RealModelTests.prepareTimed(HaloCore.ModelRegistry.parakeetUltra, .ultra)
        let runner = try RealModelTests.runner(preparation, .ultra)
        try ModelVerifier.verify(HaloCore.ModelRegistry.parakeetCtc110m, in: Self.ctcDirectory)
        let model = try await CtcBoostBackend().load(from: Self.ctcDirectory)
        var hypotheses: [CalibratedHypothesis] = []
        for item in items {
            let samples = try Self.samples(Self.data.appending(path: "\(item.id).wav"))
            let pass = try await runner.transcribe(samples, language: .en)
            let glossary = Glossary(
                entries: item.keywords.map { name in
                    GlossaryEntry(
                        canonical: name,
                        aliases: (item.spellings[name] ?? []).map { GlossaryAlias(text: $0, source: .learned) })
                })
            let terms = BoostVocabulary.make(glossary: glossary, language: .en)
            let (text, _) = try await Self.rescore(pass, samples, terms, model, Self.halo)
            hypotheses.append(CalibratedHypothesis(id: item.id, speaker: item.speaker, ctcCbw1: text))
        }
        try JSONEncoder().encode(hypotheses).write(to: Self.calibratedOutput, options: .atomic)
        #expect(hypotheses.count == items.count)
    }

    /// The live batch path's rescoring (`DictationSession`): the boosted text, or the pass's when nothing changed;
    /// with the session's build time.
    static func rescore(
        _ pass: ParakeetPass, _ samples: [Float], _ terms: [BoostTerm], _ model: any BoostModel,
        _ thresholds: VocabularyBoostingSession.Thresholds
    ) async throws -> (String, Double) {
        let start = ContinuousClock.now
        let session = try await model.makeSession(terms: terms, thresholds: thresholds)
        let build = (ContinuousClock.now - start) / .milliseconds(1)
        guard let session else { return (pass.text, build) }
        let rescored = await session.rescore(text: pass.text, tokenTimings: pass.tokenTimings, audioSamples: samples)
        return (rescored?.text ?? pass.text, build)
    }

    /// A prepared clip as 16 kHz mono Float32.
    static func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1,
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw RealModelTests.Failure(description: "\(url.lastPathComponent) is not 16 kHz mono") }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else {
            throw RealModelTests.Failure(description: "\(url.lastPathComponent) has no samples")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}
