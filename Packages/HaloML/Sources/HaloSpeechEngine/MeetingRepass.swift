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
///
/// With a `Separation` (add-meeting-speakers D4) the pass also keeps the audio it decoded, as 16-bit samples, and every
/// placed word; `finish()` tells the speakers apart and cuts the segments once. Over 4 hours it drops the audio and
/// writes the transcript without speakers. A missing model or a failed separation does the same; it never fails the
/// pass. Apple decodes with word times then, so words can be placed.
actor MeetingRepass: MeetingSessionHandling {
    /// The engine that decodes the blocks.
    enum Decoder: Sendable {
        case parakeet(any ParakeetRunner)
        case apple(any SpeechRecognizerBackend)
    }

    /// What the pass needs to tell speakers apart: the model, loaded at the end and dropped after it, and the gate
    /// that pauses the run for dictation and stops it on cancel.
    struct Separation: Sendable {
        var load: @Sendable () async -> (any SpeakerSeparation)?
        var gate: SeparationGate
    }

    /// The longest track whose audio is kept for separation (about 460 MB of 16-bit samples).
    static let separationLimitSamples = 4 * 3_600 * SpeechAudioFormat.sampleRate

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
    private let separation: Separation?
    /// Every placed word, its segment's gated state, and whether its time is its own (false for a block decoded as one
    /// span, which gets no speaker), kept while `separation` is set (segments are cut at the end).
    private var words: [(word: TimedWord, gated: Bool, timed: Bool)] = []
    /// The segments the pass would write without separation, cut block by block as that path cuts them: written when
    /// separation cannot run. For Parakeet that is the transcript the pass would have written; an Apple block keeps
    /// the text of its timed session, which the unseparated path does not open.
    private var plainSegments: [LiveTranscriptSegment] = []
    /// The decoded audio as 16-bit samples, kept for separation until the track passes the limit.
    private var kept: [Int16] = []
    private var keepsAudio: Bool
    private let separationLimit: Int

    /// How many decoded samples are kept for separation (tests).
    var keptSampleCount: Int { kept.count }

    /// `voice` is used only inside `gatedRanges`; `echo` only when the request asked for echo removal and the
    /// canceller is installed. `echoNotRemoved` is reported back when it asked and the canceller is missing.
    init(
        decoder: Decoder, scheduler: AneScheduler, engine: SpeechEngineID, language: DictationLanguage,
        echo: EchoRemoval?, voice: VoiceGate?, gatedRanges: [MeetingTimeRange], echoNotRemoved: Bool,
        separation: Separation? = nil, separationLimit: Int = MeetingRepass.separationLimitSamples
    ) {
        self.decoder = decoder
        self.scheduler = scheduler
        self.engine = engine
        self.language = language
        self.echo = echo
        self.voice = gatedRanges.isEmpty ? nil : voice
        self.gatedRanges = gatedRanges
        self.echoNotRemoved = echoNotRemoved
        self.separation = separation
        self.keepsAudio = separation != nil
        self.separationLimit = separationLimit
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
        let audioMilliseconds = received * 1_000 / SpeechAudioFormat.sampleRate
        var speakers: [SeparatedSpeaker]?
        if let separation {
            guard let separated = await separate(separation) else {
                return .failed(MeetingPassFailure(error: .sessionNotFound, stoppedMilliseconds: audioMilliseconds))
            }
            (segments, speakers) = separated
        }
        return .transcribed(
            MeetingTranscript(
                segments: segments, engine: engine, audioMilliseconds: audioMilliseconds,
                decodeMilliseconds: Int(decodeDuration / .milliseconds(1)), echoNotRemoved: echoNotRemoved,
                speakers: speakers))
    }

    /// Also stops a separation that is running or waiting, and frees its audio (add-meeting-speakers D4).
    func cancel() async {
        separation?.gate.cancel()
        mic = []
        reference = []
        pending = []
        kept = []
        words = []
        plainSegments = []
        keepsAudio = false
    }

    /// Runs the separator over the kept audio and cuts the segments by speaker. Without the model, over the limit, or
    /// after a failure, the segments are cut without speakers and `speakers` is nil. Nil when the pass was cancelled.
    private func separate(
        _ separation: Separation
    ) async -> (segments: [LiveTranscriptSegment], speakers: [SeparatedSpeaker]?)? {
        if separation.gate.isCancelled { return nil }
        let placed = words.map(\.word)
        let placedTimed = words.map(\.timed)
        let plain = plainSegments
        plainSegments = []
        let audio = kept
        kept = []
        let clock = ContinuousClock()
        let began = clock.now
        guard keepsAudio else {
            HaloLog.speech.notice("meeting speakers failed reason=long")
            return (plain, nil)
        }
        // The load (a hash check and four Core ML models) gives way to an open dictation or live meeting too.
        do {
            try await separation.gate.clear()
        } catch {
            HaloLog.speech.notice("meeting speakers failed reason=cancelled")
            return nil
        }
        guard let separator = await separation.load() else {
            if separation.gate.isCancelled { return nil }
            HaloLog.speech.notice("meeting speakers failed reason=model")
            return (plain, nil)
        }
        do {
            let turns = try await separator.turns(in: audio, gate: separation.gate)
            if separation.gate.isCancelled { return nil }
            // A block decoded as one span has no word times, so it is left without a speaker rather than guessed.
            let placedSpeakers = zip(SpeakerAlignment.speakers(for: placed, turns: turns), placedTimed).map {
                $1 ? $0 : nil
            }
            let (segments, speakers) = Self.label(cut(speakers: placedSpeakers), turns: turns)
            let ms = Int((clock.now - began) / .milliseconds(1))
            HaloLog.speech.notice(
                "meeting speakers count=\(speakers.count, privacy: .public) ms=\(ms, privacy: .public) pausedMs=\(separation.gate.pausedMilliseconds, privacy: .public)"
            )
            return (segments, speakers)
        } catch {
            if separation.gate.isCancelled || error is CancellationError {
                HaloLog.speech.notice("meeting speakers failed reason=cancelled")
                return nil
            }
            HaloLog.speech.notice(
                "meeting speakers failed reason=engine error=\(String(describing: type(of: error)), privacy: .public)")
            return (plain, nil)
        }
    }

    /// The kept words as segments, broken where the gated state or the speaker changes.
    private func cut(speakers: [Int?]) -> [LiveTranscriptSegment] {
        var segments: [LiveTranscriptSegment] = []
        var start = 0
        while start < words.count {
            var end = start + 1
            while end < words.count, words[end].gated == words[start].gated { end += 1 }
            segments += MeetingSegmenter.segments(
                words[start..<end].map(\.word), gated: words[start].gated,
                speakers: Array(speakers[start..<end]))
            start = end
        }
        return segments
    }

    /// Renumbers the speakers that own a segment in order of their first segment, and gives each its speech time from
    /// its turns. A speaker without a segment is left out.
    static func label(
        _ segments: [LiveTranscriptSegment], turns: [SpeakerTurn]
    ) -> (segments: [LiveTranscriptSegment], speakers: [SeparatedSpeaker]) {
        var order: [Int: Int] = [:]
        var original: [Int] = []
        let renumbered = segments.map { segment in
            var segment = segment
            if let speaker = segment.speaker {
                let index = order[speaker] ?? original.count
                if order[speaker] == nil {
                    order[speaker] = index
                    original.append(speaker)
                }
                segment.speaker = index
            }
            return segment
        }
        let speakers = original.map { speaker in
            SeparatedSpeaker(
                speechMilliseconds: turns.filter { $0.speaker == speaker }.reduce(0) { $0 + $1.end - $1.start })
        }
        return (renumbered, speakers)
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
        let (decoder, language, timed) = (decoder, language, separation != nil)
        let clock = ContinuousClock()
        let began = clock.now
        let (words, wordsTimed) = try await scheduler.run(.meetingRepass, engine: engine) {
            [slices, pieceStarts] () async throws -> ([TimedWord], Bool) in
            let signposter = HaloLog.signposter
            let interval = signposter.beginInterval("meetingRepassBlock", id: signposter.makeSignpostID())
            defer { signposter.endInterval("meetingRepassBlock", interval) }
            switch decoder {
            case .parakeet(let runner):
                let decoded = try await runner.transcribePieces(slices, language: language)
                let words = zip(decoded, pieceStarts).flatMap { words, pieceStart in
                    words.map {
                        TimedWord(
                            text: $0.text, startMilliseconds: $0.startMilliseconds + pieceStart,
                            endMilliseconds: $0.endMilliseconds + pieceStart)
                    }
                }
                return (words, true)
            case .apple(let backend):
                let end = block.count * 1_000 / SpeechAudioFormat.sampleRate
                let span = { (text: String) -> [TimedWord] in
                    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return text.isEmpty ? [] : [TimedWord(text: text, startMilliseconds: 0, endMilliseconds: end)]
                }
                // Telling speakers apart needs word times. Punctuation Apple left untimed (a `。`, say) joins the timed
                // word beside it. When Apple gives no times, leaves a letter or digit untimed, or its timed finish
                // fails, the block is one span without a speaker, as before.
                if timed, let session = try? await backend.makeTimedSession(language: language) {
                    await session.append(block)
                    do {
                        let (text, words) = try await session.finishWithWords(isCancelled: { false })
                        let timedWords = words.map {
                            TimedWord(
                                text: $0.text, startMilliseconds: $0.startMilliseconds,
                                endMilliseconds: $0.endMilliseconds)
                        }
                        guard let joined = Self.joiningUntimed(timedWords, text) else { return (span(text), false) }
                        return (joined, true)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        HaloLog.speech.notice("meeting speakers timed failed reason=finish")
                    }
                }
                let session = try await backend.makeSession(language: language)
                await session.append(block)
                return (span(try await session.finish().text), false)
            }
        }
        decodeDuration += clock.now - began
        let placed = words.map {
            TimedWord(
                text: $0.text, startMilliseconds: $0.startMilliseconds + offset,
                endMilliseconds: $0.endMilliseconds + offset)
        }
        let plain = MeetingSegmenter.segments(placed, gated: false).map { segment in
            var segment = segment
            segment.gated = isGated(segment.startMilliseconds)
            return segment
        }
        if separation != nil {
            plainSegments += plain
            // Cut at the end, once the speakers are known. A word is gated as its segment would be today: by where
            // the segment of words decoded with it starts.
            for range in MeetingSegmenter.groups(placed) {
                let gated = isGated(placed[range.lowerBound].startMilliseconds)
                self.words += placed[range].map { ($0, gated, wordsTimed) }
            }
            keep(block)
        } else {
            segments += plain
        }
        pending.removeFirst(count)
        blockStart += count
    }

    /// The timed words with every character of `text` they leave out joined to a word beside it: closing marks to
    /// the word before (`Hi,`, `こんにちは。`), and from the first opening mark on to the word after (`(Jon)`,
    /// `「こんにちは」`); before the first word everything joins the first, after the last the last. Each run of marks
    /// between whitespace is decided whole, by its spacing first: with whitespace before it in Apple's text and none
    /// after it, it opens (the quote in `Hi, "Jon"`, German `„Hallo`); with whitespace after it and none before, it
    /// closes (German `Hallo“`, whose mark is initial punctuation); otherwise, spaced on both sides (French `Quoi ?!`,
    /// `« bonjour`) or on neither (Japanese and Chinese), opening or initial punctuation (Ps, Pi) opens. Nil when the
    /// words are not `text` in order, whitespace aside, or what they leave out holds anything but punctuation and
    /// symbols. An empty text with no words is no words.
    static func joiningUntimed(_ words: [TimedWord], _ text: String) -> [TimedWord]? {
        // Apple's text without whitespace, each character marked by whether whitespace comes right before or after.
        let all = Array(text.unicodeScalars)
        var visible: [Unicode.Scalar] = []
        var spaceBefore: [Bool] = []
        var spaceAfter: [Bool] = []
        for (index, scalar) in all.enumerated() where !scalar.properties.isWhitespace {
            visible.append(scalar)
            spaceBefore.append(index > 0 && all[index - 1].properties.isWhitespace)
            spaceAfter.append(index + 1 < all.count && all[index + 1].properties.isWhitespace)
        }
        func string(_ range: Range<Int>) -> String { String(String.UnicodeScalarView(visible[range])) }
        // Where the marks of a gap start joining the word after: the first run that opens, or in a run decided by
        // category, its first opening or initial punctuation.
        func firstOpening(_ gap: Range<Int>) -> Int? {
            var start = gap.lowerBound
            while start < gap.upperBound {
                var end = start + 1
                while end < gap.upperBound, !spaceAfter[end - 1] { end += 1 }
                switch (spaceBefore[start], spaceAfter[end - 1]) {
                case (true, false): return start
                case (false, true): break
                default:
                    let opening = (start..<end).first {
                        let category = visible[$0].properties.generalCategory
                        return category == .openPunctuation || category == .initialPunctuation
                    }
                    if let opening { return opening }
                }
                start = end
            }
            return nil
        }
        var result = words
        var cursor = 0
        for index in result.indices {
            let word = Array(result[index].text.unicodeScalars.filter { !$0.properties.isWhitespace })
            let gapStart = cursor
            while !visible[cursor...].starts(with: word) {
                guard cursor < visible.count else { return nil }
                cursor += 1
            }
            guard isUntimable(visible[gapStart..<cursor]) else { return nil }
            let opens = index == result.startIndex ? gapStart : firstOpening(gapStart..<cursor) ?? cursor
            if index > result.startIndex { result[index - 1].text += string(gapStart..<opens) }
            result[index].text = string(opens..<cursor) + result[index].text
            cursor += word.count
        }
        guard isUntimable(visible[cursor...]) else { return nil }
        if result.isEmpty { return visible.isEmpty ? [] : nil }
        result[result.count - 1].text += string(cursor..<visible.count)
        return result
    }

    /// Punctuation and symbols: what Apple may leave untimed without the speakers losing a word.
    private static func isUntimable(_ scalars: ArraySlice<Unicode.Scalar>) -> Bool {
        scalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
                .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
                true
            default: false
            }
        }
    }

    private func isGated(_ millisecond: Int) -> Bool {
        voice != nil && gatedRanges.contains { ($0.startMilliseconds..<$0.endMilliseconds).contains(millisecond) }
    }

    /// Keeps a decoded block for separation as 16-bit samples, or drops all kept audio once the track passes the
    /// limit.
    private func keep(_ block: [Float]) {
        guard keepsAudio else { return }
        guard kept.count + block.count <= separationLimit else {
            keepsAudio = false
            kept = []
            return
        }
        kept.reserveCapacity(kept.count + block.count)
        for sample in block { kept.append(Int16((max(-1, min(1, sample)) * 32_767).rounded())) }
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
