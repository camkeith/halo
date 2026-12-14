import Foundation
import HaloCore

/// The post-meeting pass over one stored track (add-meeting-capture D10, D11). The app streams the track in order
/// (and, for a Me track on speakers, the Others track as the echo reference); the pass removes echo inside the speaker
/// spans, keeps only voice windows inside the bleed-gated spans, and splits the audio into pieces of at most 15 s (one
/// encoder window each) that each end at the quietest 200 ms of their last 4 s. Two pieces make a block of at most
/// 30 s, decoded as one `meetingRepass` scheduler job inside a `meetingRepassBlock` signpost: Parakeet with its two
/// pieces decoding at once, or Apple `SpeechTranscriber` over the whole block for the languages only it serves.
/// Segments carry track-timeline times. A failure stops the pass and reports where it stopped.
///
/// Why pieces (issue #117): FluidAudio 0.18.5 decodes a 30 s block as three full 15 s windows (silence-aligned starts
/// and an end-aligned last window), and the encoder calls of a block's windows run one after another on the ANE, so a
/// 30 s block cost about three encoder windows plus the last window's decoder loop. Two single-window pieces cost two
/// encoder windows plus one decoder loop, for the same 30 s bound on the job a dictation can wait behind.
actor MeetingRepass: MeetingSessionHandling {
    /// The engine that decodes the blocks.
    enum Decoder: Sendable {
        case parakeet(any ParakeetRunner)
        case apple(any SpeechRecognizerBackend)
    }

    /// One encoder window: FluidAudio decodes audio up to this length as a single window (`maxModelSamples`).
    static let pieceSamples = 15 * SpeechAudioFormat.sampleRate
    static let piecesPerBlock = 2
    static let blockSamples = piecesPerBlock * pieceSamples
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
        while let pieces = Self.nextBlock(pending[...], final: final) {
            try await decodeBlock(pieces: pieces)
        }
    }

    /// Decodes the next block, given as the lengths of its pieces from the start of `pending`.
    private func decodeBlock(pieces: [Int]) async throws {
        let count = pieces.reduce(0, +)
        let block = Array(pending[0..<count])
        var slices: [[Float]] = []
        var pieceStarts: [Int] = []
        var start = 0
        for length in pieces {
            slices.append(Array(block[start..<start + length]))
            pieceStarts.append(start * 1_000 / SpeechAudioFormat.sampleRate)
            start += length
        }
        let offset = blockStart * 1_000 / SpeechAudioFormat.sampleRate
        let (decoder, language) = (decoder, language)
        let clock = ContinuousClock()
        let began = clock.now
        let words = try await scheduler.run(.meetingRepass, engine: engine) { [slices, pieceStarts] in
            let signposter = HaloLog.signposter
            let interval = signposter.beginInterval("meetingRepassBlock", id: signposter.makeSignpostID())
            defer { signposter.endInterval("meetingRepassBlock", interval) }
            switch decoder {
            case .parakeet(let runner):
                let decoded = try await runner.transcribePieces(slices, language: language)
                return zip(decoded, pieceStarts).flatMap { words, pieceStart in
                    words.map {
                        TimedWord(
                            text: $0.text, startMilliseconds: $0.startMilliseconds + pieceStart,
                            endMilliseconds: $0.endMilliseconds + pieceStart)
                    }
                }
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

    /// The pieces of the next block of `samples` (their lengths from its start), or nil while more audio must arrive:
    /// up to two pieces, each split by `splitPoint` while more than 15 s remain; only the track's end (`final`) takes a
    /// shorter rest whole.
    static func nextBlock(_ samples: ArraySlice<Float>, final: Bool) -> [Int]? {
        var pieces: [Int] = []
        var start = samples.startIndex
        while pieces.count < piecesPerBlock, start < samples.endIndex {
            let rest = samples.endIndex - start
            if rest <= pieceSamples {
                // More audio may follow, and it would move this piece's end: wait, unless the track has ended.
                guard final else { return nil }
                pieces.append(rest)
            } else {
                pieces.append(splitPoint(samples[start...]))
            }
            start += pieces[pieces.count - 1]
        }
        return pieces.isEmpty ? nil : pieces
    }

    /// Where a piece that starts at `samples.startIndex` and has more than `limit` samples after it ends: the middle of
    /// the quietest 200 ms (lowest energy, the earliest on a tie) among the windows that start every 10 ms in its last
    /// 4 s, so a boundary falls between words on normal speech and no piece exceeds `limit` (15 s, one encoder window).
    /// Returns a count from the start.
    static func splitPoint(_ samples: ArraySlice<Float>, limit: Int = pieceSamples) -> Int {
        let base = samples.startIndex
        let searchStart = limit - searchSamples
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
        plan(samples).map { $0.last ?? 0 }
    }

    /// The piece ends of every block a whole track would get, as sample positions.
    static func plan(_ samples: [Float]) -> [[Int]] {
        var blocks: [[Int]] = []
        var start = 0
        while let pieces = nextBlock(samples[start...], final: true) {
            var ends: [Int] = []
            for length in pieces {
                start += length
                ends.append(start)
            }
            blocks.append(ends)
        }
        return blocks
    }
}
