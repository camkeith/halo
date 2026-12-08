import AVFoundation
import Darwin
import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// The ASR benchmark runner (add-asr-benchmarks D4, D5, D10). Opt-in only: `make bench` sets
/// `TEST_RUNNER_HALO_BENCH=1` and writes `build/bench/plan.json`. Transcribes every prepared clip of the planned sets
/// (`make bench-data`) through `SpeechEngine` as a dictation, cleans it as a dictation into a text field, and writes
/// one JSON line per clip to `build/bench/runs/<run>/<set>.jsonl` plus the merged `meta.json` that
/// `Evals/asr-bench/bench.py` documents. Reads the installed store and never writes in it or uses the network;
/// prints set names and counts only, never transcript text.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_BENCH"] == "1"), .serialized)
struct AsrBenchTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    struct Plan: Decodable {
        var sets: [String]
        var engine: String
        var variant: String
        var limit: Int?
        var run: String
        var commit: String
        var cleanup: Bool
    }

    struct Case: Decodable {
        var id: String
        var audio: String
    }

    /// The repository root: Packages/HaloML/Tests/HaloSpeechEngineTests/<this file>, five levels up.
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let bench = repoRoot.appending(path: "build/bench", directoryHint: .isDirectory)

    /// The bench measures what s1-mini writes, not whether a busy Mac meets the product's 250 ms (D5).
    static let benchDeadlineMilliseconds = 10_000
    static let readinessTimeout = Duration.seconds(180)
    static let chunkSamples = SpeechAudioFormat.sampleRate / 10
    static let fluidAudioVersion = "0.18.5"

    static func spec(for engine: SpeechEngineID) -> ModelSpec? {
        switch engine {
        case .ultra: HaloCore.ModelRegistry.parakeetUltra
        case .parakeetV2: HaloCore.ModelRegistry.parakeetV2
        case .appleSpeech: nil
        }
    }

    @Test func run() async throws {
        // As `HaloSpeech.xpc` does: FluidAudio's debug lines carry transcript text and cost time per chunk.
        SpeechLibraryLogging.apply()
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: Self.bench.appending(path: "plan.json")))
        guard let engineID = SpeechEngineID(rawValue: plan.engine), let spec = Self.spec(for: engineID) else {
            throw Failure(description: "unknown engine \(plan.engine); use ultra or parakeetV2")
        }
        guard ["default", "split2"].contains(plan.variant) else {
            throw Failure(description: "unknown variant \(plan.variant); use default or split2")
        }
        let engine = SpeechEngine(specs: [engineID: spec], keepAlive: {})
        try await Self.waitUntilReady(engine, engineID)

        let runDirectory = Self.bench.appending(path: "runs/\(plan.run)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        for set in plan.sets {
            let setDirectory = Self.bench.appending(path: "data/\(set)", directoryHint: .isDirectory)
            let casesURL = setDirectory.appending(path: "cases.jsonl")
            guard FileManager.default.fileExists(atPath: casesURL.path) else {
                print("\(set): not prepared; run make bench-data")
                continue
            }
            var cases = try String(contentsOf: casesURL, encoding: .utf8).split(separator: "\n").map {
                try JSONDecoder().decode(Case.self, from: Data($0.utf8))
            }
            if let limit = plan.limit { cases = Array(cases.prefix(limit)) }
            let start = Date()
            let loadStart = Self.loadAverage()
            let output = runDirectory.appending(path: "\(set).jsonl")
            try Data().write(to: output)
            let handle = try FileHandle(forWritingTo: output)
            defer { try? handle.close() }
            print("\(set): \(cases.count) clips")
            for (index, clip) in cases.enumerated() {
                let samples = try Self.samples(setDirectory.appending(path: clip.audio))
                var record = try await Self.transcribe(samples, engine: engine, engineID: engineID, plan: plan)
                if plan.cleanup {
                    record.merge(await Self.clean(record["raw"] as? String ?? "", engine: engine)) { $1 }
                } else {
                    // `BENCH_CLEANUP=0`: ASR only, for the D10 experiments, which compare raw WER.
                    record.merge(Self.uncleaned(record["raw"] as? String ?? "")) { $1 }
                }
                record["id"] = clip.id
                record["seconds"] = Self.decimal(Double(samples.count) / Double(SpeechAudioFormat.sampleRate), 3)
                var line = try JSONSerialization.data(
                    withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
                line.append(0x0A)
                try handle.write(contentsOf: line)
                if (index + 1) % 100 == 0 { print("\(set): \(index + 1) of \(cases.count)") }
            }
            try Self.mergeMeta(
                at: runDirectory.appending(path: "meta.json"), set: set,
                entry: [
                    "limit": plan.limit.map { $0 as Any } ?? NSNull(), "engine": plan.engine, "engineId": spec.id,
                    "model": ["repo": spec.repo, "revision": spec.revision],
                    "cleanupModel": [
                        "repo": HaloCore.ModelRegistry.s1MiniQ4KM.repo,
                        "revision": HaloCore.ModelRegistry.s1MiniQ4KM.revision,
                    ],
                    "fluidAudio": Self.fluidAudioVersion, "variant": plan.variant, "cleanup": plan.cleanup,
                    "commit": plan.commit,
                    "start": Self.timestamp(start), "end": Self.timestamp(Date()), "loadStart": loadStart,
                    "loadEnd": Self.loadAverage(), "power": Self.powerSource(),
                ])
            print("\(set): done \(cases.count) clips")
        }
    }

    /// `prepare()` alone queues the Parakeet load and then s1-mini (D4); a second `cleanup.load` would hash and load
    /// the GGUF again, so the suite only polls.
    static func waitUntilReady(_ engine: SpeechEngine, _ engineID: SpeechEngineID) async throws {
        _ = await engine.prepare()
        let deadline = ContinuousClock.now + readinessTimeout
        while true {
            let status = await engine.status
            let states = [(engineID.rawValue, status.engines[engineID] ?? .notInstalled), ("s1-mini", status.cleanup)]
            if states.allSatisfy({ $0.1 == .ready }) { return }
            for (name, state) in states {
                switch state {
                case .notInstalled:
                    throw Failure(
                        description:
                            "\(name) is not installed; install Parakeet Ultra and s1-mini with "
                            + "-HaloInstallOnboardingModels YES (Parakeet v2 from Settings, Models)")
                case .failed: throw Failure(description: "\(name) failed to load")
                case .loading, .ready: break
                }
            }
            guard ContinuousClock.now < deadline else {
                throw Failure(description: "the models were not ready within \(readinessTimeout)")
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// A prepared clip as 16 kHz mono Float32.
    static func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == Double(SpeechAudioFormat.sampleRate),
            file.processingFormat.channelCount == 1,
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(max(file.length, 1)))
        else { throw Failure(description: "\(url.lastPathComponent) is not 16 kHz mono") }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else {
            throw Failure(description: "\(url.lastPathComponent) has no samples")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    /// The clip as one dictation (or, for `split2` on a clip over 15 s and at most 30 s, two): `raw`, `asrMs` (first
    /// append to the return of `finish()`), `finalMs` (`finish()` alone) and `mode`.
    static func transcribe(
        _ samples: [Float], engine: SpeechEngine, engineID: SpeechEngineID, plan: Plan
    ) async throws -> [String: Any] {
        let parts: [ArraySlice<Float>]
        if plan.variant == "split2", let cut = splitPoint(samples: samples) {
            parts = [samples[..<cut], samples[cut...]]
        } else {
            parts = [samples[...]]
        }
        var texts: [String] = []
        var asr = Duration.zero
        var final = Duration.zero
        var mode = TranscriptionMode.batch.rawValue
        for part in parts {
            let session: any TranscriptionSession
            let begun = await engine.beginSession(
                language: .en, kind: .dictation, finishing: { true }, preferred: engineID)
            switch begun {
            case .success(let (served, opened)):
                guard served == engineID else {
                    await opened.cancel()
                    throw Failure(description: "the session used \(served.rawValue), not \(engineID.rawValue)")
                }
                session = opened
            case .failure(let error): throw Failure(description: "beginSession failed: \(error)")
            }
            let clock = ContinuousClock()
            let start = clock.now
            var index = part.startIndex
            while index < part.endIndex {
                let end = min(index + chunkSamples, part.endIndex)
                await session.append(Array(part[index..<end]))
                index = end
            }
            let finishStart = clock.now
            let result = try await session.finish()
            let done = clock.now
            asr += done - start
            final += done - finishStart
            texts.append(result.text.trimmingCharacters(in: .whitespacesAndNewlines))
            mode = parts.count > 1 ? "split2" : result.mode.rawValue
        }
        return [
            "raw": texts.filter { !$0.isEmpty }.joined(separator: " "), "asrMs": milliseconds(asr),
            "finalMs": milliseconds(final), "mode": mode,
        ]
    }

    /// `DictationCleanup.run` with no caret context and an ordinary text field (D5): route, pipeline, trim, casing
    /// pass. The control is the shipped default in `CleanupSettings` (style Standard, Format lists on); the model
    /// request's deadline is lifted as `CleanupHarnessTests` does.
    static func clean(_ raw: String, engine: SpeechEngine) async -> [String: Any] {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let (route, reason) = CleanupRouting.route(
            enabled: true, language: .en, rulesOnlyApp: false, lowPower: false, words: CleanupRouting.wordCount(raw))
        let cleanup = await engine.cleanup
        let clock = ContinuousClock()
        let start = clock.now
        let outcome = await CleanupPipeline.run(
            transcript: raw, language: .en, route: route, reason: reason,
            control: CleanupControl(style: .standard, lists: true, email: false), terminal: false
        ) { request in
            var request = request
            request.deadlineMilliseconds = benchDeadlineMilliseconds
            return await cleanup.generate(request)
        }
        let cleaned = CasingPass.apply(
            outcome.text.trimmingCharacters(in: .whitespaces), context: nil, language: .en, style: .standard)
        let elapsed = clock.now - start
        return [
            "cleaned": cleaned, "route": outcome.route.rawValue,
            "reason": outcome.reason == .none ? NSNull() : outcome.reason.rawValue,
            "trip": outcome.trip.map { $0.rawValue as Any } ?? NSNull(), "cleanupMs": milliseconds(elapsed),
            "modelAttempted": route == .model,
        ]
    }

    /// A clip of a run without cleanup: the raw words stand as the cleaned text, with no route.
    static func uncleaned(_ raw: String) -> [String: Any] {
        [
            "cleaned": raw.trimmingCharacters(in: .whitespacesAndNewlines), "route": NSNull(), "reason": NSNull(),
            "trip": NSNull(), "cleanupMs": NSNull(), "modelAttempted": false,
        ]
    }

    /// The `split2` cut (D10 E2), as a sample index: for a clip over 15 s and at most 30 s, the centre of the quietest
    /// 200 ms window (100 ms hop) whose centre lies between `max(seconds - 15, 5)` and 15 s, so both parts take one
    /// batch pass. Nil for any other length.
    static func splitPoint(samples: [Float]) -> Int? {
        let rate = SpeechAudioFormat.sampleRate
        let limit = DictationSession.batchLimitSamples
        guard samples.count > limit, samples.count <= 2 * limit else { return nil }
        let window = rate / 5
        let hop = rate / 10
        let low = max(samples.count - limit, 5 * rate)
        var best: (centre: Int, energy: Float)?
        var start = max(0, low - window / 2)
        while start + window <= samples.count, start + window / 2 <= limit {
            let centre = start + window / 2
            if centre >= low {
                var energy: Float = 0
                for sample in samples[start..<(start + window)] { energy += sample * sample }
                if energy < (best?.energy ?? .infinity) { best = (centre, energy) }
            }
            start += hop
        }
        return best?.centre
    }

    /// Writes this set's entry into `meta.json`, keeping every other set's entry; the Mac fields are written once and
    /// a run on a different Mac fails (D4).
    static func mergeMeta(at url: URL, set: String, entry: [String: Any]) throws {
        var meta: [String: Any] = [:]
        if let data = try? Data(contentsOf: url) {
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure(description: "meta.json is not an object")
            }
            meta = existing
        }
        let mac: [String: Any] = [
            "chip": sysctlString("machdep.cpu.brand_string"), "model": sysctlString("hw.model"),
            "memoryBytes": Int(ProcessInfo.processInfo.physicalMemory),
            "macOS": command("/usr/bin/sw_vers", ["-productVersion"]),
            "macOSBuild": command("/usr/bin/sw_vers", ["-buildVersion"]),
        ]
        for (key, value) in mac {
            if let old = meta[key], !(old as AnyObject).isEqual(value) {
                throw Failure(description: "meta.json was written on another Mac (\(key) differs); use a new BENCH_RUN")
            }
            meta[key] = value
        }
        var sets = meta["sets"] as? [String: Any] ?? [:]
        sets[set] = entry
        meta["sets"] = sets
        try JSONSerialization.data(
            withJSONObject: meta, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        ).write(
            to: url, options: .atomic)
    }

    static func milliseconds(_ duration: Duration) -> Int {
        Int((duration / .milliseconds(1)).rounded())
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    /// `vm.loadavg`: 1, 5 and 15 minutes.
    static func loadAverage() -> [Decimal] {
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)
        return load.map { decimal($0, 2) }
    }

    /// A number JSONSerialization writes with exactly `places` decimals (a Double would print as 158.27000000000001).
    static func decimal(_ value: Double, _ places: Int) -> Decimal {
        Decimal(string: String(format: "%.\(places)f", value)) ?? Decimal(value)
    }

    static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The first line of a command's output, trimmed; "unknown" when it cannot run.
    static func command(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return "unknown" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let line = String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
        return line.isEmpty ? "unknown" : line.trimmingCharacters(in: .whitespaces)
    }

    /// The power source `pmset -g batt` names first, for example "AC Power".
    static func powerSource() -> String {
        let line = command("/usr/bin/pmset", ["-g", "batt"])
        let parts = line.split(separator: "'")
        return parts.count >= 2 ? String(parts[1]) : line
    }
}

struct AsrBenchRunnerTests {
    private static let plan = AsrBenchTests.Plan(
        sets: [], engine: "ultra", variant: "default", limit: nil, run: "test", commit: "test", cleanup: true)

    @Test func recordsSlidingWindowForDefaultLongClip() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(.ultra)
        let runner = FakeRunner()
        let loader = FakeLoader(runners: [.ultra: runner])
        let engine = SpeechEngine(
            loader: loader.load, apple: FakeAppleBackend(languages: []), root: store.root, specs: store.specs,
            keepAlive: {}, cleanup: CleanupEngine(spec: store.cleanupSpec, loader: FakeCleanupLoader().load))
        _ = await engine.prepare()
        await eventually("fake Ultra ready") { await engine.status.engines[.ultra] == .ready }

        let samples = [Float](repeating: 0, count: 22 * SpeechAudioFormat.sampleRate)
        let record = try await AsrBenchTests.transcribe(samples, engine: engine, engineID: .ultra, plan: Self.plan)

        #expect(record["mode"] as? String == "slidingWindow")
        let sliding = try #require(runner.calls.withLock { $0.slidingSessions.first })
        #expect(sliding.calls.withLock { $0.samples.count } == samples.count)
    }

    @Test func rejectsFallbackAndNamesBothEngines() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let apple = FakeAppleBackend(languages: [.en])
        let engine = SpeechEngine(
            loader: FakeLoader(runners: [:]).load, apple: apple, root: store.root, specs: [:], keepAlive: {},
            cleanup: CleanupEngine(spec: store.cleanupSpec, loader: FakeCleanupLoader().load))

        let error = await #expect(throws: AsrBenchTests.Failure.self) {
            _ = try await AsrBenchTests.transcribe([0], engine: engine, engineID: .ultra, plan: Self.plan)
        }
        #expect(error?.description == "the session used appleSpeech, not ultra")
        let session = try #require(apple.sessions.withLock { $0.first })
        #expect(session.calls.withLock { $0.cancelled && $0.samples.isEmpty && !$0.finished })
    }
}

struct AsrBenchCleanupTests {
    @Test func recordsRulesForFortyOneWords() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let engine = SpeechEngine(
            root: store.root, specs: [:], keepAlive: {},
            cleanup: CleanupEngine(spec: store.cleanupSpec, loader: FakeCleanupLoader().load))
        let raw = Array(repeating: "word", count: 41).joined(separator: " ")

        let record = await AsrBenchTests.clean(raw, engine: engine)

        #expect(record["route"] as? String == "rules")
        #expect(record["reason"] as? String == "tooLong")
        #expect(record["modelAttempted"] as? Bool == false)
    }

    @Test func marksModelAttemptOnDeadlineFallback() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.installCleanup()
        let cleanup = CleanupEngine(spec: store.cleanupSpec, loader: { _, _ in DeadlineRunner() })
        try #require(await cleanup.load(root: store.root) == .ready)
        let engine = SpeechEngine(root: store.root, specs: [:], keepAlive: {}, cleanup: cleanup)

        let record = await AsrBenchTests.clean("Send it Thursday.", engine: engine)
        #expect(record["route"] as? String == "rules")
        #expect(record["reason"] as? String == "deadline")
        #expect(record["modelAttempted"] as? Bool == true)
    }

    private struct DeadlineRunner: CleanupRunner {
        func generate(_ request: CleanupModelRequest, arrival: ContinuousClock.Instant) async -> CleanupModelReply {
            CleanupModelReply(text: nil, failure: .deadline, modelMilliseconds: nil)
        }
    }
}

/// The `split2` cut point (D10 E2); always runs.
struct SplitPointTests {
    static let rate = SpeechAudioFormat.sampleRate

    static func tone(seconds: Double, silence: ClosedRange<Double>? = nil) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { index in
            let time = Double(index) / Double(rate)
            if let silence, silence.contains(time) { return 0 }
            return Float(0.5 * sin(2 * Double.pi * 440 * time))
        }
    }

    @Test func cutsAtTheQuietWindow() throws {
        let cut = try #require(AsrBenchTests.splitPoint(samples: Self.tone(seconds: 22, silence: 9.9...10.1)))
        #expect(abs(Double(cut) / Double(Self.rate) - 10.0) <= 0.1)
    }

    @Test func keepsBothPartsWithinOneBatchPass() throws {
        let samples = Self.tone(seconds: 29.5)
        let cut = try #require(AsrBenchTests.splitPoint(samples: samples))
        #expect(cut <= DictationSession.batchLimitSamples)
        #expect(samples.count - cut <= DictationSession.batchLimitSamples)
    }

    @Test func leavesShortAndVeryLongClipsWhole() {
        #expect(AsrBenchTests.splitPoint(samples: Self.tone(seconds: 14)) == nil)
        #expect(AsrBenchTests.splitPoint(samples: Self.tone(seconds: 31)) == nil)
    }
}
