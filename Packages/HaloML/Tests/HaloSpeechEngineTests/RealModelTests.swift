import AVFoundation
import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// Real models on the dev Mac (add-speech-service D12). Opt-in only: `TEST_RUNNER_HALO_MODEL_TESTS=1 make test`.
/// Reads the installed store at `ModelStoreLocation.defaultRoot()`, never writes or downloads, and synthesizes its
/// audio with `/usr/bin/say` into a temporary directory it deletes.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"), .serialized)
struct RealModelTests {
    static let sentence =
        "The quick brown fox jumps over the lazy dog. Please move the design review to Tuesday at three."
    static let expected = "quick brown fox"

    /// Loaded once per test process: the first load compiles Ultra for this process (11 to 59 s).
    static let ultra = Task { await prepareTimed(HaloCore.ModelRegistry.parakeetUltra, .ultra) }

    static var v2Installed: Bool {
        let directory = ModelStoreLocation.installDirectory(
            for: HaloCore.ModelRegistry.parakeetV2, root: ModelStoreLocation.defaultRoot())
        return FileManager.default.fileExists(atPath: directory.path)
    }

    static func appleEnglishInstalled() async -> Bool {
        await AppleSpeechBackend().installedLanguages().contains(.en)
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func prepareTimed(_ spec: ModelSpec, _ engine: SpeechEngineID) async -> ParakeetPreparation {
        let start = ContinuousClock.now
        let preparation = await ParakeetBackend.prepare(
            spec: spec, engine: engine, root: ModelStoreLocation.defaultRoot(), load: ParakeetBackend.liveLoader)
        print("RealModelTests: \(engine.rawValue) prepared in \(ContinuousClock.now - start)")
        return preparation
    }

    static func runner(_ preparation: ParakeetPreparation, _ engine: SpeechEngineID) throws -> any ParakeetRunner {
        switch preparation {
        case .loaded(let runner): return runner
        case .notInstalled where engine == .ultra:
            throw Failure(description: "install Parakeet Ultra with -HaloInstallOnboardingModels YES")
        case .notInstalled: throw Failure(description: "\(engine.rawValue) is not installed")
        case .failed(let description): throw Failure(description: "\(engine.rawValue) failed: \(description)")
        }
    }

    /// `say` into a fresh temporary directory as 16 kHz mono Float32, read back, directory deleted.
    func speech(_ text: String = Self.sentence) throws -> [Float] {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "x.wav")
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "--file-format=WAVE", "--data-format=LEF32@16000", text]
        try say.run()
        say.waitUntilExit()
        guard say.terminationStatus == 0 else { throw Failure(description: "say exited \(say.terminationStatus)") }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1,
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
            case .some = try? file.read(into: buffer), let channel = buffer.floatChannelData?[0]
        else { throw Failure(description: "say did not produce 16 kHz mono Float32") }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    /// Appends in 100 ms chunks, as the app will.
    func transcribe(_ samples: [Float], on session: any TranscriptionSession) async throws -> (
        text: String, mode: TranscriptionMode, boost: BoostOutcome?
    ) {
        var start = 0
        while start < samples.count {
            let end = min(start + SpeechAudioFormat.sampleRate / 10, samples.count)
            await session.append(Array(samples[start..<end]))
            start = end
        }
        return try await session.finish()
    }

    func parakeetSession(_ runner: any ParakeetRunner, _ engine: SpeechEngineID) -> DictationSession {
        DictationSession(runner: runner, scheduler: AneScheduler(), engine: engine, language: .en, rewarm: {})
    }

    /// Nothing wrote inside the Ultra install (a directory modification date would miss a file rewritten in a bundle).
    func expectUltraUnchanged() throws {
        let spec = HaloCore.ModelRegistry.parakeetUltra
        try ModelVerifier.verify(
            spec, in: ModelStoreLocation.installDirectory(for: spec, root: ModelStoreLocation.defaultRoot()))
    }

    @Test func ultraBatch() async throws {
        let runner = try Self.runner(await Self.ultra.value, .ultra)
        let result = try await transcribe(try speech(), on: parakeetSession(runner, .ultra))
        #expect(result.mode == .batch)
        #expect(result.text.lowercased().contains(Self.expected))
        try expectUltraUnchanged()
    }

    @Test func ultraSlidingWindow() async throws {
        let runner = try Self.runner(await Self.ultra.value, .ultra)
        let once = try speech()
        let result = try await transcribe(once + once + once, on: parakeetSession(runner, .ultra))
        #expect(result.mode == .slidingWindow)
        #expect(result.text.lowercased().contains(Self.expected))
        try expectUltraUnchanged()
    }

    @Test func ultraPrewarm() async throws {
        let runner = try Self.runner(await Self.ultra.value, .ultra)
        try await runner.prewarm()
        try expectUltraUnchanged()
    }

    @Test(.enabled("Parakeet v2 is not installed", { Self.v2Installed }))
    func v2Batch() async throws {
        let preparation = await Self.prepareTimed(HaloCore.ModelRegistry.parakeetV2, .parakeetV2)
        let runner = try Self.runner(preparation, .parakeetV2)
        let result = try await transcribe(try speech(), on: parakeetSession(runner, .parakeetV2))
        #expect(result.mode == .batch)
        #expect(result.text.lowercased().contains(Self.expected))
    }

    @Test(.enabled("the en-US speech asset is not installed", { await Self.appleEnglishInstalled() }))
    func appleEnglish() async throws {
        let session = try await AppleSpeechBackend().makeSession(language: .en)
        let result = try await transcribe(try speech(), on: session)
        #expect(result.text.lowercased().contains(Self.expected))
    }

    /// s1-mini through the real pipeline (add-dictation-cleanup task 4.3): the model card's example takes the model
    /// route, applies the correction, and leaves the CPU as the only ggml device.
    @Test func cleanupSmoke() async throws {
        let engine = CleanupEngine()
        let start = ContinuousClock.now
        let state = await engine.load(root: ModelStoreLocation.defaultRoot())
        print("RealModelTests: s1-mini loaded in \(ContinuousClock.now - start)")
        guard state == .ready else {
            throw Failure(
                description: "s1-mini is not ready: \(state); install it with -HaloInstallOnboardingModels YES")
        }
        let outcome = await CleanupPipeline.run(
            transcript: "so um i need to like send the the report by uh friday no wait make that thursday",
            language: .en, route: .model, reason: .none,
            control: CleanupControl(style: .standard, lists: false, email: false), terminal: false,
            generate: { request in
                // The first request on a cold engine can pass the production deadline on a busy Mac; the
                // deadline itself is checked in `cleanupDeadlineAborts`.
                var request = request
                request.deadlineMilliseconds = 10_000
                return await engine.generate(request)
            })
        print(
            "RealModelTests: cleanup route=\(outcome.route) reason=\(outcome.reason) ms=\(outcome.modelMilliseconds ?? -1)"
        )
        #expect(outcome.route == .model)
        #expect(!outcome.text.lowercased().contains("friday"))
        #expect(outcome.text.contains("Thursday"))
        let devices = LlamaRuntime.backendDevices()
        #expect(devices.count == 1)
        #expect(devices.first?.isCPU == true)
        #expect(!devices.contains { $0.name.contains("Metal") || $0.name.contains("MTL") })
        let spec = HaloCore.ModelRegistry.s1MiniQ4KM
        try ModelVerifier.verify(
            spec, in: ModelStoreLocation.installDirectory(for: spec, root: ModelStoreLocation.defaultRoot()))
    }

    /// The service-side deadline (spec "Deadline"): a 1 ms deadline stops decoding and replies `deadline` with no
    /// time, and the next request on the same engine still gets text, so the prefix cache survives the abort.
    @Test func cleanupDeadlineAborts() async throws {
        let engine = CleanupEngine()
        guard await engine.load(root: ModelStoreLocation.defaultRoot()) == .ready else {
            throw Failure(description: "s1-mini is not ready; install it with -HaloInstallOnboardingModels YES")
        }
        let control = CleanupControl(style: .standard, lists: false, email: false)
        let text = "so i need to send the report by friday no wait make that thursday"
        let aborted = await engine.generate(CleanupModelRequest(text: text, control: control, deadlineMilliseconds: 1))
        #expect(aborted.failure == .deadline)
        #expect(aborted.text == nil)
        #expect(aborted.modelMilliseconds == nil)
        let next = await engine.generate(
            CleanupModelRequest(text: text, control: control, deadlineMilliseconds: 10_000))
        #expect(next.failure == nil)
        #expect(next.text?.contains("Thursday") == true)
    }
}
