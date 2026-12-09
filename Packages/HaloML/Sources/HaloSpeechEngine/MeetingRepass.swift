import Foundation
import HaloCore

/// The post-meeting pass over one stored track (add-meeting-capture D10, D11). The app streams the track in order
/// (and, for a Me track on speakers, the Others track as the echo reference); the pass removes echo inside the speaker
/// spans, keeps only voice windows inside the bleed-gated spans, splits the audio into blocks of at most 30 s that each
/// end at the quietest 200 ms of their last 4 s, and decodes each block as one `meetingRepass` scheduler job inside a
/// `meetingRepassBlock` signpost: Parakeet with the library defaults, or Apple `SpeechTranscriber` for the languages
/// only it serves. Segments carry track-timeline times. A failure stops the pass and reports where it stopped.
actor MeetingRepass: MeetingSessionHandling {
    /// The engine that decodes the blocks.
    enum Decoder: Sendable {
        case parakeet(any ParakeetRunner)
        case apple(any SpeechRecognizerBackend)
    }

    static let blockSamples = 30 * SpeechAudioFormat.sampleRate
    static let searchSamples = 4 * SpeechAudioFormat.sampleRate
    static let quietSamples = SpeechAudioFormat.sampleRate / 5
    static let hopSamples = SpeechAudioFormat.sampleRate / 100

    private let decoder: Decoder
    private let scheduler: AneScheduler
    private let engine: SpeechEngineID
    private let language: DictationLanguage
    private let echo: EchoRemoval?
    private let voice: VoiceGate?
    private let gatedRanges: [MeetingTimeRange]
    private let echoNotRemoved: Bool
    /// Me samples and reference samples waiting for each other (echo removal only).
    private var mic: [Float] = []
    private var reference: [Float] = []
    /// Processed audio from `blockStart`, not yet decoded.
    private var pending: [Float] = []
    private var blockStart = 0
    private var received = 0
    private var segments: [LiveTranscriptSegment] = []
    private var decodeDuration: Duration = .zero
    private var failure: MeetingPassFailure?

    /// `voice` is used only inside `gatedRanges`; `echo` only when the request asked for echo removal and the
    /// canceller is installed. `echoNotRemoved` is reported back when it asked and the canceller is missing.
    init(
        decoder: Decoder, scheduler: AneScheduler, engine: SpeechEngineID, language: DictationLanguage,
        echo: EchoRemoval?, voice: VoiceGate?, gatedRanges: [MeetingTimeRange], echoNotRemoved: Bool
    ) {
        self.decoder = decoder
        self.scheduler = scheduler
        self.engine = engine
        self.language = language
        self.echo = echo
        self.voice = gatedRanges.isEmpty ? nil : voice
        self.gatedRanges = gatedRanges
        self.echoNotRemoved = echoNotRemoved
    }

    func append(_ samples: [Float]) async -> LiveTranscriptUpdate {
        received += samples.count
        if echo != nil {
            mic += samples
            await attempt { try await self.removeEcho(final: false) }
        } else {
            await attempt { try await self.stage(samples, final: false) }
        }
        return LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [])
    }

    func appendReference(_ samples: [Float]) async {
        guard echo != nil else { return }
        reference += samples
        await attempt { try await self.removeEcho(final: false) }
    }

    func finish() async -> MeetingTranscriptOutcome {
        if echo != nil {
            await attempt { try await self.removeEcho(final: true) }
        } else {
            await attempt { try await self.stage([], final: true) }
        }
        if let failure { return .failed(failure) }
        return .transcribed(
            MeetingTranscript(
                segments: segments, engine: engine,
                audioMilliseconds: received * 1_000 / SpeechAudioFormat.sampleRate,
                decodeMilliseconds: Int(decodeDuration / .milliseconds(1)), echoNotRemoved: echoNotRemoved))
    }

    func cancel() async {
        mic = []
        reference = []
        pending = []
    }

    /// Runs one step unless the pass already failed; a thrown error stops the pass at the current block.
    private func attempt(_ step: () async throws -> Void) async {
        guard failure == nil else { return }
        do {
            try await step()
        } catch {
            let stopped = blockStart * 1_000 / SpeechAudioFormat.sampleRate
            failure = MeetingPassFailure(
                error: .engineFailed(description: String(describing: type(of: error))), stoppedMilliseconds: stopped)
            pending = []
            HaloLog.speech.error(
                "meetingRepass failed stoppedMs=\(stopped, privacy: .public) error=\(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }

    /// Feeds every Me sample that has its reference through echo removal; at the end, a missing reference is silence.
    private func removeEcho(final: Bool) async throws {
        guard let echo else { return }
        if final, reference.count < mic.count {
            reference += [Float](repeating: 0, count: mic.count - reference.count)
        }
        let count = min(mic.count, reference.count)
        var output = try await echo.process(mic: Array(mic[0..<count]), reference: Array(reference[0..<count]))
        mic.removeFirst(count)
        reference.removeFirst(count)
        if final { output += try await echo.finish() }
        try await stage(output, final: final)
    }

    /// Applies bleed gating, then decodes every full block, or everything at the end.
    private func stage(_ samples: [Float], final: Bool) async throws {
        if let voice {
            let gated = gatedRanges.map {
                $0.startMilliseconds * SpeechAudioFormat.sampleRate / 1_000..<$0.endMilliseconds
                    * SpeechAudioFormat.sampleRate / 1_000
            }
            var windows = try await voice.append(samples) { start in
                gated.contains { $0.overlaps(start..<start + VoiceGate.windowSamples) }
            }
            if final {
                windows.append(try await voice.drain { tail in gated.contains { $0.overlaps(tail) } })
            }
            for window in windows {
                pending += window.speech == false ? [Float](repeating: 0, count: window.samples.count) : window.samples
            }
        } else {
            pending += samples
        }
        while pending.count >= Self.blockSamples || (final && !pending.isEmpty) {
            // More audio may follow a full block, so it splits; only the track's end takes the rest whole.
            let count = final && pending.count <= Self.blockSamples ? pending.count : Self.splitPoint(pending[...])
            try await decodeBlock(count: count)
        }
    }

    private func decodeBlock(count: Int) async throws {
        let block = Array(pending[0..<count])
        let offset = blockStart * 1_000 / SpeechAudioFormat.sampleRate
        let (decoder, language) = (decoder, language)
        let clock = ContinuousClock()
        let began = clock.now
        let words = try await scheduler.run(.meetingRepass, engine: engine) {
            let signposter = HaloLog.signposter
            let interval = signposter.beginInterval("meetingRepassBlock", id: signposter.makeSignpostID())
            defer { signposter.endInterval("meetingRepassBlock", interval) }
            switch decoder {
            case .parakeet(let runner):
                return try await runner.transcribeWords(block, language: language)
            case .apple(let backend):
                // Apple returns text only: the block is one span.
                let session = try await backend.makeSession(language: language)
                await session.append(block)
                let text = try await session.finish().text.trimmingCharacters(in: .whitespacesAndNewlines)
                let end = block.count * 1_000 / SpeechAudioFormat.sampleRate
                return text.isEmpty ? [] : [TimedWord(text: text, startMilliseconds: 0, endMilliseconds: end)]
            }
        }
        decodeDuration += clock.now - began
        let placed = words.map {
            TimedWord(
                text: $0.text, startMilliseconds: $0.startMilliseconds + offset,
                endMilliseconds: $0.endMilliseconds + offset)
        }
        segments += MeetingSegmenter.segments(placed, gated: false).map { segment in
            var segment = segment
            segment.gated =
                voice != nil
                && gatedRanges.contains {
                    ($0.startMilliseconds..<$0.endMilliseconds).contains(segment.startMilliseconds)
                }
            return segment
        }
        pending.removeFirst(count)
        blockStart += count
    }

    /// Where a block that starts at `samples.startIndex` and holds at least 30 s ends: the middle of the quietest
    /// 200 ms (lowest energy, the earliest on a tie) among the windows that start every 10 ms in its last 4 s, so a
    /// boundary falls between words on normal speech and no block exceeds 30 s. Returns a count from the start.
    static func splitPoint(_ samples: ArraySlice<Float>) -> Int {
        let base = samples.startIndex
        let searchStart = blockSamples - searchSamples
        var squares = [Double](repeating: 0, count: searchSamples + 1)
        for index in 0..<searchSamples {
            let sample = Double(samples[base + searchStart + index])
            squares[index + 1] = squares[index] + sample * sample
        }
        var best = 0
        var bestEnergy = Double.infinity
        for start in stride(from: 0, through: searchSamples - quietSamples, by: hopSamples) {
            let energy = squares[start + quietSamples] - squares[start]
            if energy < bestEnergy {
                bestEnergy = energy
                best = start
            }
        }
        return searchStart + best + quietSamples / 2
    }

    /// The block ends a whole track would get, as sample positions (the last is the track's end).
    static func blockEnds(_ samples: [Float]) -> [Int] {
        var ends: [Int] = []
        var start = 0
        while start < samples.count {
            let rest = samples.count - start
            start += rest <= blockSamples ? rest : splitPoint(samples[start...])
            ends.append(start)
        }
        return ends
    }
}
