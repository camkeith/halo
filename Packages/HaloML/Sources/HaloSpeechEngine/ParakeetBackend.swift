import AVFoundation
@preconcurrency import CoreML
import FluidAudio
import Foundation
import HaloCore

/// What preparing one Parakeet model gave (add-speech-service D3 steps 1 to 3).
enum ParakeetPreparation {
    case notInstalled
    case failed(description: String)
    case loaded(any ParakeetRunner)
}

/// Verifies and loads Parakeet Ultra and v2 from the model store, on the CPU and Neural Engine only (D3). All
/// FluidAudio calls sit here, behind `ParakeetRunner` and `SlidingSession` (K3).
public enum ParakeetBackend {
    /// Never `.all`, never the GPU (synthesis D3).
    public static func configuration() -> MLModelConfiguration {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        return configuration
    }

    /// The FluidAudio model for an engine; nil for Apple. No engine maps to v3.
    public static func asrVersion(for engine: SpeechEngineID) -> AsrModelVersion? {
        switch engine {
        case .ultra: .ultra
        case .parakeetV2: .v2
        case .appleSpeech: nil
        }
    }

    /// The live loader: `AsrModels.loadLocal` is synchronous and a first compile takes 11 to 59 s, so it runs on
    /// `loadQueue`, never on the engine actor or a cooperative-pool thread (D3 step 3).
    public static let liveLoader: ParakeetLoader = { directory, engine in
        guard let version = asrVersion(for: engine) else {
            throw SpeechServiceError.engineFailed(description: "\(engine.rawValue) is not a Parakeet engine")
        }
        let models = try await onLoadQueue {
            try AsrModels.loadLocal(from: directory, version: version, configuration: configuration())
        }
        let manager = AsrManager()
        try await manager.loadModels(models)
        // The repass's second lane shares the loaded models: no second load or compile, only its own decoder.
        let lane = AsrManager()
        try await lane.loadModels(models)
        return FluidAudioRunner(models: models, manager: manager, lane: lane)
    }

    private static let loadQueue = DispatchQueue(label: "io.github.camkeith.halo.speech.load", qos: .utility)

    /// Also used by `WordBoosting` to verify the boosting model off the cooperative pool.
    static func onLoadQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            loadQueue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    /// D3 steps 1 to 3 for one model: no install directory gives `.notInstalled`; a verification failure, or a
    /// `CtcHead.mlmodelc` the manifest does not list (FluidAudio would open it unverified), gives `.failed`; otherwise
    /// `load` runs exactly once on the verified install directory.
    static func prepare(
        spec: ModelSpec, engine: SpeechEngineID, root: URL, load: ParakeetLoader
    ) async -> ParakeetPreparation {
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        guard FileManager.default.fileExists(atPath: directory.path) else { return .notInstalled }
        do {
            // Hashing about 600 MB takes a fraction of a second warm, longer cold: keep it off the pool too.
            try await onLoadQueue { try ModelVerifier.verify(spec, in: directory) }
        } catch {
            return .failed(description: "verification failed: \(error)")
        }
        let ctcHead = "CtcHead.mlmodelc"
        if FileManager.default.fileExists(atPath: directory.appending(path: ctcHead).path),
            !spec.files.contains(where: { $0.path.hasPrefix(ctcHead + "/") })
        {
            return .failed(description: "unverified \(ctcHead) in the install directory")
        }
        do {
            return .loaded(try await load(directory, engine))
        } catch {
            return .failed(description: "load failed: \(error)")
        }
    }
}

/// A loaded Parakeet model: the `AsrModels`, one `AsrManager` for batch passes and a second one over the same models,
/// so the two pieces of a repass block decode at once (add-meeting-capture D11).
final class FluidAudioRunner: ParakeetRunner {
    private let models: AsrModels
    private let manager: AsrManager
    private let lane: AsrManager

    init(models: AsrModels, manager: AsrManager, lane: AsrManager) {
        self.models = models
        self.manager = manager
        self.lane = lane
    }

    func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> ParakeetPass {
        // The README's older API is wrong here: the decoder state is fresh per pass and passed inout.
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(
            samples, decoderState: &state, language: SpeechRouting.languageHint(for: language))
        return ParakeetPass(text: result.text, tokenTimings: result.tokenTimings ?? [])
    }

    /// `AsrManager.transcribe` with a fresh decoder state, the caller holding the scheduler slot (add-meeting-capture
    /// D8). Audio under 1 s is padded with silence, since the library refuses clips under 300 ms; padding adds no words.
    func transcribeWords(_ samples: [Float], language: DictationLanguage) async throws -> [TimedWord] {
        try await Self.words(samples, language: language, on: manager)
    }

    /// The first piece on the batch manager and the second on the lane, concurrently: each piece of at most 15 s is
    /// one encoder window, so a block's two windows share the ANE and their decoder loops overlap on the CPU
    /// (add-meeting-capture D11, issue #117). More pieces than lanes decode in order.
    func transcribePieces(_ pieces: [[Float]], language: DictationLanguage) async throws -> [[TimedWord]] {
        let lanes = [manager, lane]
        guard pieces.count <= lanes.count else {
            var results: [[TimedWord]] = []
            for piece in pieces { results.append(try await Self.words(piece, language: language, on: manager)) }
            return results
        }
        return try await withThrowingTaskGroup(of: (Int, [TimedWord]).self) { group in
            for (index, piece) in pieces.enumerated() {
                let lane = lanes[index]
                group.addTask { (index, try await Self.words(piece, language: language, on: lane)) }
            }
            var results = [[TimedWord]](repeating: [], count: pieces.count)
            for try await (index, words) in group { results[index] = words }
            return results
        }
    }

    private static func words(
        _ samples: [Float], language: DictationLanguage, on manager: AsrManager
    ) async throws -> [TimedWord] {
        let minimum = SpeechAudioFormat.sampleRate
        let audio = samples.count < minimum ? samples + [Float](repeating: 0, count: minimum - samples.count) : samples
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(
            audio, decoderState: &state, language: SpeechRouting.languageHint(for: language))
        return buildWordTimings(from: result.tokenTimings ?? []).map {
            TimedWord(
                text: $0.word, startMilliseconds: Int(($0.startTime * 1_000).rounded()),
                endMilliseconds: Int(($0.endTime * 1_000).rounded()))
        }
    }

    /// With `boost`, the window is configured for boosting before it streams (add-personalization D6). A boost
    /// configuration that fails leaves the window unboosted: boosting never breaks transcription. Every window's
    /// updates are collected, boosted or not, for the speech time and the replacements (add-speech-timing D3).
    func makeSlidingSession(language: DictationLanguage, boost: (any BoostSession)?) async throws
        -> any SlidingSession
    {
        let manager = SlidingWindowAsrManager(
            config: SlidingWindowAsrConfig.default.applying(language: SpeechRouting.languageHint(for: language)))
        try await manager.loadModels(models)
        var boosted = false
        if let boost { boosted = (try? await boost.configure(manager)) != nil }
        let updates = await manager.transcriptionUpdates
        try await manager.startStreaming(source: .microphone)
        return FluidAudioSlidingSession(manager: manager, updates: updates, boosted: boosted)
    }

    /// Runs the encoder once on zero input (D6): every declared input is a zero array of its declared shape and
    /// type, and `mel_length` is the full mel frame count, as FluidAudio's `declaringFullMelLength` builds it.
    func prewarm() async throws {
        guard let encoder = models.encoder else { throw SpeechServiceError.engineFailed(description: "no encoder") }
        let inputs = encoder.modelDescription.inputDescriptionsByName
        guard let melShape = inputs["mel"]?.multiArrayConstraint?.shape, melShape.count == 3 else {
            throw SpeechServiceError.engineFailed(description: "encoder has no 3-d mel input")
        }
        var features: [String: MLFeatureValue] = [:]
        for (name, description) in inputs {
            guard let constraint = description.multiArrayConstraint else { continue }
            let array = try MLMultiArray(shape: constraint.shape, dataType: constraint.dataType)
            array.withUnsafeMutableBytes { bytes, _ in _ = bytes.initializeMemory(as: UInt8.self, repeating: 0) }
            if name == "mel_length" { array[0] = melShape[2] }
            features[name] = MLFeatureValue(multiArray: array)
        }
        _ = try await encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: features))
    }
}

/// FluidAudio's sliding window over 16 kHz mono buffers (D5). A task collects every window update: in FluidAudio
/// 0.18.5 each update's text joins the final text, confirmed or not (`updateTranscriptionState`), so every update's
/// replacements and token onsets are in it (add-personalization D6, add-speech-timing D3).
final class FluidAudioSlidingSession: SlidingSession {
    /// The timing and replacement inputs of the updates so far. Each update also carries the confirmed transcript
    /// so far, so the collector keeps only these instead of every update.
    private struct WindowMetadata: Sendable {
        var tokenStarts: [Double] = []
        var replacements: [BoostReplacement]?

        init(boosted: Bool) {
            replacements = boosted ? [] : nil
        }

        mutating func append(_ update: SlidingWindowTranscriptionUpdate) {
            tokenStarts.append(contentsOf: update.tokenTimings.lazy.map(\.startTime))
            replacements?.append(contentsOf: FluidAudioSlidingSession.replacements(in: update))
        }

        var result: (replacements: [BoostReplacement]?, speechMilliseconds: Int?) {
            (replacements, SpeechTime.milliseconds(tokenStarts: tokenStarts))
        }
    }

    private let manager: SlidingWindowAsrManager
    private let collector: Task<WindowMetadata, Never>

    init(
        manager: SlidingWindowAsrManager, updates: AsyncStream<SlidingWindowTranscriptionUpdate>, boosted: Bool
    ) {
        self.manager = manager
        collector = Task {
            var metadata = WindowMetadata(boosted: boosted)
            for await update in updates { metadata.append(update) }
            return metadata
        }
    }

    /// Folds the updates of one window session: the replacements only when it was boosted, and the speech time of
    /// every update's token onsets, confirmed or not. Update times are absolute from the start of the stream, and a
    /// word re-decoded in the next window lands within a few frames of its first onset, so it counts once
    /// (add-speech-timing D3).
    static func fold(_ updates: [SlidingWindowTranscriptionUpdate], boosted: Bool) -> (
        replacements: [BoostReplacement]?, speechMilliseconds: Int?
    ) {
        var metadata = WindowMetadata(boosted: boosted)
        for update in updates { metadata.append(update) }
        return metadata.result
    }

    /// One update's applied replacements.
    static func replacements(in update: SlidingWindowTranscriptionUpdate) -> [BoostReplacement] {
        CtcBoostSession.replacements(update.ctcReplacements ?? [])
    }

    func append(_ samples: [Float]) async throws {
        guard !samples.isEmpty else { return }
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechAudioFormat.sampleRate), channels: 1,
                interleaved: false),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let channel = buffer.floatChannelData?[0]
        else { throw SpeechServiceError.engineFailed(description: "cannot allocate an audio buffer") }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        await manager.streamAudio(buffer)
    }

    /// `finish()` waits for the last window but leaves the update stream open; `cancel()` after it ends the stream,
    /// so the collector drains every buffered update and returns.
    func finish() async throws -> (
        text: String, boostReplacements: [BoostReplacement]?, speechMilliseconds: Int?
    ) {
        let text: String
        do {
            text = try await manager.finish()
        } catch {
            await manager.cancel()
            throw error
        }
        await manager.cancel()
        let folded = await collector.value.result
        return (text, folded.replacements, folded.speechMilliseconds)
    }

    func cancel() async {
        await manager.cancel()
    }
}
