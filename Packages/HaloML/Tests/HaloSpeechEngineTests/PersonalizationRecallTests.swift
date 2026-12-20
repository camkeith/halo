import AVFoundation
import FluidAudio
import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// Stage 1 of the term-recall harness (add-personalization D20). Opt-in only: `TEST_RUNNER_HALO_MODEL_TESTS=1 make
/// test`, after `make personalization-eval-data`. Transcribes each prepared clip with the installed Ultra, rescores the
/// pass with CTC boosting at Halo's `cbw 1, minSimilarity 0.6` and at `cbw 0, minSimilarity 0.7` (each clip's call
/// list as the vocabulary, built as the app builds it), and writes `build/eval/personalization-hypotheses.json`.
/// Reads prepared local files and the installed store only: no network, no download, nothing written in the store.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"), .serialized)
struct PersonalizationRecallTests {
    /// Under `xcodebuild test` the working directory is not the repository, so the root comes from this file.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let split = ProcessInfo.processInfo.environment["HALO_EARNINGS_SPLIT"] ?? "dev"
    static let data = root.appending(path: "build/eval/earnings22-\(split)")
    static let output = root.appending(path: "build/eval/personalization-hypotheses.json")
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

        var hypotheses: [Hypothesis] = []
        for item in cases {
            let samples = try Self.samples(Self.data.appending(path: item.audio))
            let pass = try await runner.transcribe(samples, language: .en)
            let glossary = Glossary(entries: item.keywords.map { GlossaryEntry(canonical: $0) })
            let terms = BoostVocabulary.make(glossary: glossary, language: .en)
            let (cbw1, cbw1Build) = try await Self.rescore(pass, samples, terms, model, Self.halo)
            let (cbw0, cbw0Build) = try await Self.rescore(pass, samples, terms, model, Self.strict)
            hypotheses.append(
                Hypothesis(
                    id: item.id, ultra: pass.text, ctcCbw1: cbw1, ctcCbw0: cbw0,
                    buildMillisecondsCbw1: cbw1Build, buildMillisecondsCbw0: cbw0Build))
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(hypotheses).write(to: Self.output, options: .atomic)
        #expect(hypotheses.count == cases.count)
        #expect(hypotheses.allSatisfy { !$0.ultra.isEmpty })
        print("PersonalizationRecallTests: \(hypotheses.count) clips written")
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
