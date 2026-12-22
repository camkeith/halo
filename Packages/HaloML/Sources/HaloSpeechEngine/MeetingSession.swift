import Foundation
import HaloCore

/// An open meeting session in the service, live or repass (add-meeting-capture D7). The responder feeds it in the
/// order the calls arrived.
protocol MeetingSessionHandling: Sendable {
    /// Appends track samples; a live session replies with its caption update, a repass with an empty one.
    func append(_ samples: [Float]) async -> LiveTranscriptUpdate
    /// Others-track samples aligned with the Me samples (repass with echo reference only).
    func appendReference(_ samples: [Float]) async
    /// Bleed gating of a live Me session.
    func setGate(_ on: Bool) async
    func finish() async -> MeetingTranscriptOutcome
    func cancel() async
}

extension MeetingSessionHandling {
    func appendReference(_ samples: [Float]) async {}
    func setGate(_ on: Bool) async {}
}

/// Live captions and speech flags for one meeting track (add-meeting-capture D8, D9, D10). Halo drives the windows
/// itself: each time 11 s of new audio plus 2 s of right context are buffered, one 15 s window (2 s left context,
/// 11 s center, 2 s right context) is decoded with the resident Parakeet runner inside one `meetingLive` scheduler
/// slot and one `meetingLiveHop` signpost. Words starting in the center become confirmed segments on the session
/// timeline; words in the right context are the volatile tail. With no runner (a language without live captions)
/// the session only returns speech flags and keeps no samples, which is also what an always-on session is
/// (add-always-on D7). While bleed gating is on, windows the detector did not flag as speech
/// reach the ring as silence, and their segments are marked `gated`; with no detector, gating changes nothing.
actor MeetingSession: MeetingSessionHandling {
    static let centerSamples = 11 * SpeechAudioFormat.sampleRate
    static let contextSamples = 2 * SpeechAudioFormat.sampleRate

    private let runner: (any ParakeetRunner)?
    private let scheduler: AneScheduler
    private let engine: SpeechEngineID
    private let language: DictationLanguage
    private var voice: VoiceGate?
    /// Session samples from `ringStart`; only the next window's left context and later are kept. With no runner no
    /// window is ever decoded, so nothing is kept and `ringStart` counts the samples alone (add-always-on D7): an
    /// always-on session, or a meeting track in a language without live captions, would otherwise hold about 64 KB a
    /// second for as long as it is open.
    private var ring: [Float] = []
    private var ringStart = 0
    /// The first sample of the next window's center.
    private var center = 0
    private var gated = false
    private var confirmed: [LiveTranscriptSegment] = []
    private var volatile = ""
    private var decodeDuration: Duration = .zero

    private var total: Int { ringStart + ring.count }

    /// Test support: how many samples the session holds. Without a runner it is always 0 (add-always-on D7).
    var heldSamples: Int { ring.count }

    init(
        runner: (any ParakeetRunner)?, scheduler: AneScheduler, engine: SpeechEngineID, language: DictationLanguage,
        voice: VoiceGate?
    ) {
        self.runner = runner
        self.scheduler = scheduler
        self.engine = engine
        self.language = language
        self.voice = voice
    }

    func append(_ samples: [Float]) async -> LiveTranscriptUpdate {
        var flags: [Bool] = []
        if let voice {
            do {
                for window in try await voice.append(samples) {
                    let speech = window.speech ?? false
                    flags.append(speech)
                    keep(gated && !speech ? [Float](repeating: 0, count: window.samples.count) : window.samples)
                }
            } catch {
                // The detector failed: this session continues without flags, and nothing is gated. The gate still
                // holds every sample of this append that did not reach the ring.
                HaloLog.speech.error(
                    "meetingLive vad failed error=\(String(describing: type(of: error)), privacy: .public)")
                self.voice = nil
                keep(await voice.drain().samples)
            }
        } else {
            keep(samples)
        }
        while runner != nil, total - center >= Self.centerSamples + Self.contextSamples {
            await decodeWindow(end: center + Self.centerSamples + Self.contextSamples, last: false)
        }
        defer { confirmed = [] }
        return LiveTranscriptUpdate(confirmed: confirmed, volatile: volatile, speech: flags)
    }

    func setGate(_ on: Bool) async {
        gated = on
    }

    /// Counts the samples, and keeps them only while a runner can decode a window from them.
    private func keep(_ samples: [Float]) {
        if runner == nil {
            ringStart += samples.count
        } else {
            ring += samples
        }
    }

    /// Decodes the remaining window (center from `center` to the end, no right context) and returns every confirmed
    /// segment not yet sent.
    func finish() async -> MeetingTranscriptOutcome {
        if let voice {
            do {
                let gateTail = gated && runner != nil
                let tail = try await voice.drain { _ in gateTail }
                keep(tail.speech == false ? [Float](repeating: 0, count: tail.samples.count) : tail.samples)
            } catch {
                // Keep the tail available for captions if the detector fails, as in append.
                HaloLog.speech.error(
                    "meetingLive vad failed error=\(String(describing: type(of: error)), privacy: .public)")
                self.voice = nil
                keep(await voice.drain().samples)
            }
        }
        if runner != nil, total > center { await decodeWindow(end: total, last: true) }
        let transcript = MeetingTranscript(
            segments: confirmed, engine: engine,
            audioMilliseconds: total * 1_000 / SpeechAudioFormat.sampleRate,
            decodeMilliseconds: Int(decodeDuration / .milliseconds(1)))
        confirmed = []
        volatile = ""
        return .transcribed(transcript)
    }

    func cancel() async {
        ring = []
        confirmed = []
    }

    /// Decodes `[center - 2 s, end)`; words starting before `center + 11 s` (or anywhere, for the last window) are
    /// confirmed, later ones become the volatile tail. A failed window is skipped and logged; the final pass redoes it.
    private func decodeWindow(end: Int, last: Bool) async {
        guard let runner else { return }
        let start = max(0, center - Self.contextSamples)
        let window = Array(ring[(start - ringStart)..<(end - ringStart)])
        let centerEnd = last ? end : center + Self.centerSamples
        let (language, wasGated) = (language, gated && voice != nil)
        let clock = ContinuousClock()
        let began = clock.now
        do {
            let words = try await scheduler.run(.meetingLive, engine: engine) {
                let signposter = HaloLog.signposter
                let interval = signposter.beginInterval("meetingLiveHop", id: signposter.makeSignpostID())
                defer { signposter.endInterval("meetingLiveHop", interval) }
                return try await runner.transcribeWords(window, language: language)
            }
            let offset = start * 1_000 / SpeechAudioFormat.sampleRate
            let (centerStartMs, centerEndMs) = (
                center * 1_000 / SpeechAudioFormat.sampleRate, centerEnd * 1_000 / SpeechAudioFormat.sampleRate
            )
            let placed = words.map {
                TimedWord(
                    text: $0.text, startMilliseconds: $0.startMilliseconds + offset,
                    endMilliseconds: $0.endMilliseconds + offset)
            }
            let centerWords = placed.filter {
                $0.startMilliseconds >= centerStartMs && $0.startMilliseconds < centerEndMs
            }
            confirmed += MeetingSegmenter.segments(centerWords, gated: wasGated)
            volatile = placed.filter { $0.startMilliseconds >= centerEndMs }.map(\.text).joined(separator: " ")
        } catch {
            HaloLog.speech.error(
                "meetingLive decode failed error=\(String(describing: type(of: error)), privacy: .public)")
        }
        decodeDuration += clock.now - began
        center = centerEnd
        let keepFrom = max(0, center - Self.contextSamples)
        if keepFrom > ringStart {
            ring.removeFirst(keepFrom - ringStart)
            ringStart = keepFrom
        }
    }
}

/// Groups timed words into transcript segments: a segment ends after a word that ends a sentence (`.`, `?`, `!`, `。`,
/// `？`, `！`), before a pause of at least 1 s, and, when speakers are given, where the speaker changes
/// (add-meeting-capture D9, D11; add-meeting-speakers D4). Words are joined with a space, except next to a Chinese or
/// Japanese character.
enum MeetingSegmenter {
    static let pauseMilliseconds = 1_000
    static let sentenceEnds: Set<Character> = [".", "?", "!", "。", "？", "！"]

    /// `speakers`, when given, has one entry per word; a segment carries its words' speaker.
    static func segments(_ words: [TimedWord], gated: Bool, speakers: [Int?]? = nil) -> [LiveTranscriptSegment] {
        groups(words, speakers: speakers).map { range in
            LiveTranscriptSegment(
                startMilliseconds: words[range.lowerBound].startMilliseconds,
                endMilliseconds: words[range.upperBound - 1].endMilliseconds,
                text: join(words[range].map(\.text)), gated: gated,
                speaker: speakers.flatMap { range.lowerBound < $0.count ? $0[range.lowerBound] : nil })
        }
    }

    /// The index ranges of `words` that make one segment each, in order; together they cover every word.
    static func groups(_ words: [TimedWord], speakers: [Int?]? = nil) -> [Range<Int>] {
        func speaker(_ index: Int) -> Int? {
            speakers.flatMap { index < $0.count ? $0[index] : nil }
        }
        var groups: [Range<Int>] = []
        var start = 0
        for index in words.indices {
            if index > start,
                words[index].startMilliseconds - words[index - 1].endMilliseconds >= pauseMilliseconds
                    || (speakers != nil && speaker(index) != speaker(start))
            {
                groups.append(start..<index)
                start = index
            }
            if endsSentence(words[index].text) {
                groups.append(start..<(index + 1))
                start = index + 1
            }
        }
        if start < words.count { groups.append(start..<words.count) }
        return groups
    }

    static func endsSentence(_ text: String) -> Bool {
        text.last.map { sentenceEnds.contains($0) } ?? false
    }

    /// The words with a space between two, unless the character on either side of the gap is Chinese or Japanese.
    static func join(_ texts: [String]) -> String {
        var joined = ""
        for text in texts where !text.isEmpty {
            if let last = joined.last, let first = text.first, !isSpaceless(last), !isSpaceless(first) {
                joined += " "
            }
            joined += text
        }
        return joined
    }

    /// Han, kana and the CJK punctuation block: scripts written without spaces between words.
    static func isSpaceless(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3000...0x303F, 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                0xFF00...0xFFEF, 0x20000...0x2FA1F:
                true
            default: false
            }
        }
    }
}
