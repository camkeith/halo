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

    // MARK: Meetings (add-meeting-capture tasks 6.8 and 6.9)

    static let meetingScript = """
        Good morning everyone. Let's start with the launch plan for the new release. The design review moved to \
        Tuesday at three, and the marketing team needs the final screenshots by Friday. Sarah will send the \
        budget numbers after lunch. We agreed to keep the beta small, about two hundred people, and to collect \
        feedback for two weeks before the wider rollout. Any questions before we move on to hiring?
        """

    static func installed(_ spec: ModelSpec) -> Bool {
        FileManager.default.fileExists(
            atPath: ModelStoreLocation.installDirectory(for: spec, root: ModelStoreLocation.defaultRoot()).path)
    }

    /// The script spoken once and repeated to `seconds`, with its reference words.
    func meetingFixture(seconds: Int) throws -> (samples: [Float], words: [String]) {
        let once = try speech(Self.meetingScript) + [Float](repeating: 0, count: SpeechAudioFormat.sampleRate)
        let total = seconds * SpeechAudioFormat.sampleRate
        var samples: [Float] = []
        var repeats = 0
        while samples.count + once.count <= total {
            samples += once
            repeats += 1
        }
        samples += [Float](repeating: 0, count: total - samples.count)
        let words = Self.normalized(Self.meetingScript)
        return (samples, Array((0..<repeats).map { _ in words }.joined()))
    }

    static func normalized(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
    }

    /// Word error rate of `hypothesis` against `reference` (word-level Levenshtein distance over the reference length).
    static func wordErrorRate(_ hypothesis: [String], _ reference: [String]) -> Double {
        var previous = Array(0...hypothesis.count)
        for (i, word) in reference.enumerated() {
            var current = [i + 1] + [Int](repeating: 0, count: hypothesis.count)
            for (j, guess) in hypothesis.enumerated() {
                current[j + 1] = min(previous[j] + (word == guess ? 0 : 1), previous[j + 1] + 1, current[j] + 1)
            }
            previous = current
        }
        return Double(previous[hypothesis.count]) / Double(max(reference.count, 1))
    }

    static func machine() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var brand = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0)
        let chip = String(decoding: brand.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let power = ProcessInfo.processInfo.isLowPowerModeEnabled ? "low power" : "normal power"
        return "\(chip), macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(power)"
    }

    static func peakResidentMegabytes() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss) / (1_024 * 1_024)
    }

    @Test func meetingRepassBudgetAndBlockSplit() async throws {
        let runner = try Self.runner(await Self.ultra.value, .ultra)
        let (samples, reference) = try meetingFixture(seconds: 600)
        let clock = ContinuousClock()
        // One whole-file call first: the K4 comparison, and it leaves the models warm for the timed passes after it.
        let wholeStart = clock.now
        let whole = try await runner.transcribeWords(samples, language: .en)
        let wholeMs = Int((clock.now - wholeStart) / .milliseconds(1))
        // The blocks decoded directly at the test's priority, outside the scheduler: separates the block split's own
        // cost from the priority of `meetingRepass` jobs.
        let ends = MeetingRepass.blockEnds(samples)
        let directStart = clock.now
        var blockStart = 0
        for end in ends {
            _ = try await runner.transcribeWords(Array(samples[blockStart..<end]), language: .en)
            blockStart = end
        }
        let directMs = Int((clock.now - directStart) / .milliseconds(1))
        // K4's fallback, 60 s blocks, timed through the scheduler for the lead's block-length decision.
        let fallbackStart = clock.now
        let fallbackScheduler = AneScheduler()
        for start in stride(from: 0, to: samples.count, by: 60 * SpeechAudioFormat.sampleRate) {
            let block = Array(samples[start..<min(samples.count, start + 60 * SpeechAudioFormat.sampleRate)])
            _ = try await fallbackScheduler.run(.meetingRepass, engine: .ultra) {
                try await runner.transcribeWords(block, language: .en)
            }
        }
        let fallbackMs = Int((clock.now - fallbackStart) / .milliseconds(1))
        let repass = MeetingRepass(
            decoder: .parakeet(runner), scheduler: AneScheduler(), engine: .ultra, language: .en, echo: nil,
            voice: nil, gatedRanges: [], echoNotRemoved: false)
        var start = 0
        while start < samples.count {
            let end = min(start + SpeechAudioFormat.sampleRate, samples.count)
            _ = await repass.append(Array(samples[start..<end]))
            start = end
        }
        guard case .transcribed(let transcript) = await repass.finish() else { throw Failure(description: "failed") }
        let blockWER = Self.wordErrorRate(
            Self.normalized(transcript.segments.map(\.text).joined(separator: " ")), reference)
        let wholeWER = Self.wordErrorRate(Self.normalized(whole.map(\.text).joined(separator: " ")), reference)
        print(
            "RealModelTests: repass 600 s in \(ends.count) blocks asrMs=\(transcript.decodeMilliseconds) blocksDirectMs=\(directMs) sixtySecondBlocksMs=\(fallbackMs) wholeFileMs=\(wholeMs) blockWER=\(blockWER) wholeWER=\(wholeWER) differencePoints=\((blockWER - wholeWER) * 100) on \(Self.machine())"
        )
        #expect(transcript.decodeMilliseconds <= 3_000)
        #expect(!transcript.segments.isEmpty)
        try expectUltraUnchanged()
    }

    @Test func meetingLiveCaptionsOnBothTracks() async throws {
        let runner = try Self.runner(await Self.ultra.value, .ultra)
        let scheduler = AneScheduler()
        let me = MeetingSession(runner: runner, scheduler: scheduler, engine: .ultra, language: .en, voice: nil)
        let others = MeetingSession(runner: runner, scheduler: scheduler, engine: .ultra, language: .en, voice: nil)
        let (samples, _) = try meetingFixture(seconds: 60)
        let reversed = Array(
            samples[(30 * SpeechAudioFormat.sampleRate)...] + samples[..<(30 * SpeechAudioFormat.sampleRate)])
        var meSegments: [LiveTranscriptSegment] = []
        var othersSegments: [LiveTranscriptSegment] = []
        for second in 0..<60 {
            let range = (second * SpeechAudioFormat.sampleRate)..<((second + 1) * SpeechAudioFormat.sampleRate)
            meSegments += await me.append(Array(samples[range])).confirmed
            othersSegments += await others.append(Array(reversed[range])).confirmed
        }
        for (session, isMe) in [(me, true), (others, false)] {
            guard case .transcribed(let transcript) = await session.finish() else {
                throw Failure(description: "failed")
            }
            if isMe { meSegments += transcript.segments } else { othersSegments += transcript.segments }
        }
        print("RealModelTests: live 60 s me=\(meSegments.count) others=\(othersSegments.count) segments")
        #expect(!meSegments.isEmpty)
        #expect(!othersSegments.isEmpty)
        #expect(Self.normalized(meSegments.map(\.text).joined(separator: " ")).contains("budget"))
    }

    @Test(.enabled("Silero VAD is not installed", { Self.installed(HaloCore.ModelRegistry.sileroVad) }))
    func meetingVoiceGateLoadsSileroFromTheStore() async throws {
        let directory = ModelStoreLocation.installDirectory(
            for: HaloCore.ModelRegistry.sileroVad, root: ModelStoreLocation.defaultRoot())
        try ModelVerifier.verify(HaloCore.ModelRegistry.sileroVad, in: directory)
        let detector = try await VoiceGate.liveLoader(directory)
        let gate = VoiceGate(stream: await detector.makeStream())
        let (samples, _) = try meetingFixture(seconds: 60)
        var flags: [Bool] = []
        var start = 0
        while start < samples.count {
            let end = min(start + SpeechAudioFormat.sampleRate, samples.count)
            flags += try await gate.append(Array(samples[start..<end])).compactMap(\.speech)
            start = end
        }
        // Spoken windows: 256 ms windows whose RMS is clearly above silence, held through the stream's own 0.75 s
        // minimum silence (`VadSegmentationConfig.minSilenceDuration`, the 3 windows a flag stays on after speech),
        // so the reference counts a speech segment the way the flags do.
        let voiced = stride(from: 0, to: samples.count - VoiceGate.windowSamples + 1, by: VoiceGate.windowSamples)
            .map { index in
                let window = samples[index..<index + VoiceGate.windowSamples]
                return (window.map { $0 * $0 }.reduce(0, +) / Float(window.count)).squareRoot() > 0.01
            }
        let hangover = 3
        let spoken = voiced.indices.filter { voiced[max(0, $0 - hangover)...$0].contains(true) }.count
        let detected = flags.filter { $0 }.count
        print(
            "RealModelTests: silero detected=\(detected) spoken=\(spoken) voiced=\(voiced.filter { $0 }.count) windows=\(flags.count)"
        )
        #expect(abs(Double(detected - spoken)) <= Double(spoken) * 0.1)
    }

    @Test(.enabled("LocalVQE is not installed", { Self.installed(HaloCore.ModelRegistry.localVqe) }))
    func meetingEchoRemovalTime() async throws {
        let directory = ModelStoreLocation.installDirectory(
            for: HaloCore.ModelRegistry.localVqe, root: ModelStoreLocation.defaultRoot())
        try ModelVerifier.verify(HaloCore.ModelRegistry.localVqe, in: directory)
        let removal = EchoRemoval(
            canceller: try await EchoRemoval.liveLoader(directory),
            speakerRanges: [MeetingTimeRange(startMilliseconds: 0, endMilliseconds: 600_000)])
        let (mic, _) = try meetingFixture(seconds: 600)
        let reference = Array(mic[(SpeechAudioFormat.sampleRate * 7)...] + mic[..<(SpeechAudioFormat.sampleRate * 7)])
        let clock = ContinuousClock()
        let began = clock.now
        var output: [Float] = []
        var start = 0
        while start < mic.count {
            let end = min(start + SpeechAudioFormat.sampleRate, mic.count)
            output += try await removal.process(
                mic: Array(mic[start..<end]), reference: Array(reference[start..<end]))
            start = end
        }
        output += try await removal.finish()
        let ms = Int((clock.now - began) / .milliseconds(1))
        print(
            "RealModelTests: localvqe 600 s ms=\(ms) peakResidentMB=\(Self.peakResidentMegabytes()) on \(Self.machine())"
        )
        #expect(output.count == mic.count)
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
