import Foundation

/// The language a dictation session is transcribed in; always explicit, never detected (add-speech-service D4).
public enum DictationLanguage: String, Codable, CaseIterable, Sendable {
    case en, de, fr, es, pt, it, nl, bg, hr, cs, da, et, fi, el, hu, lv, lt, mt, pl, ro, sk, sl, sv, ru, uk
    case ja, zh

    /// Whether Parakeet Ultra covers the language; `ja` and `zh` go only to Apple `SpeechTranscriber`.
    public var isUltraLanguage: Bool {
        switch self {
        case .ja, .zh: false
        default: true
        }
    }
}

/// The PCM that crosses XPC: 16 kHz, one channel, little-endian Float32 (add-speech-service D2).
public enum SpeechAudioFormat {
    public static let sampleRate = 16_000

    /// Little-endian Float32 bytes in memory that is zeroed when the last copy is freed, so audio sent to a
    /// service (a dictation, or a recording decrypted for a timing pass) leaves no plain bytes behind
    /// (add-transcript-player D9).
    public static func data(from samples: [Float]) -> Data {
        data(from: samples, released: nil)
    }

    /// `released` sees the bytes after zeroing, just before they are freed (tests).
    static func data(from samples: [Float], released: (@Sendable (UnsafeRawBufferPointer) -> Void)?) -> Data {
        let count = samples.count * 4
        guard count > 0 else { return Data() }
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 4)
        for (index, sample) in samples.enumerated() {
            bytes.storeBytes(of: sample.bitPattern.littleEndian, toByteOffset: index * 4, as: UInt32.self)
        }
        return Data(
            bytesNoCopy: bytes, count: count,
            deallocator: .custom { pointer, length in
                _ = memset_s(pointer, length, 0, length)
                released?(UnsafeRawBufferPointer(start: pointer, count: length))
                pointer.deallocate()
            })
    }

    /// Throws `invalidAudio` when the byte count is not a multiple of 4.
    public static func samples(from data: Data) throws(SpeechServiceError) -> [Float] {
        guard data.count.isMultiple(of: 4) else { throw .invalidAudio }
        return data.withUnsafeBytes { raw in
            (0..<raw.count / 4).map { index in
                Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)))
            }
        }
    }
}

/// The engines the speech service can route a session to. No v3, no GPU engine.
public enum SpeechEngineID: String, Codable, Sendable, Equatable, CaseIterable {
    case ultra, parakeetV2, appleSpeech
}

/// Where one engine stands in the service.
public enum SpeechEngineState: Codable, Sendable, Equatable {
    case notInstalled
    case loading
    case ready
    case failed(description: String)
}

/// The reply to `prepare` and `status`.
public struct SpeechServiceStatus: Codable, Sendable, Equatable {
    public var engines: [SpeechEngineID: SpeechEngineState]
    public var appleLanguages: [DictationLanguage]
    /// The s1-mini cleanup model's load in the service (add-dictation-cleanup D2, D7).
    public var cleanup: SpeechEngineState
    /// The word-boosting model (add-personalization D6); an older payload without it decodes as `notInstalled`.
    public var boosting: SpeechEngineState

    public init(
        engines: [SpeechEngineID: SpeechEngineState], appleLanguages: [DictationLanguage],
        cleanup: SpeechEngineState = .notInstalled, boosting: SpeechEngineState = .notInstalled
    ) {
        self.engines = engines
        self.appleLanguages = appleLanguages
        self.cleanup = cleanup
        self.boosting = boosting
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        engines = try container.decode([SpeechEngineID: SpeechEngineState].self, forKey: .engines)
        appleLanguages = try container.decode([DictationLanguage].self, forKey: .appleLanguages)
        cleanup = try container.decodeIfPresent(SpeechEngineState.self, forKey: .cleanup) ?? .notInstalled
        boosting = try container.decodeIfPresent(SpeechEngineState.self, forKey: .boosting) ?? .notInstalled
    }

    /// Which engine serves a language, evaluated once at `beginSession` (add-speech-service D4). There is no
    /// detection: every session names its language. The D4 table: English falls Ultra, v2, Apple; de, fr, es, pt, it
    /// fall Ultra, Apple; the other Ultra languages have only Ultra; ja and zh have only Apple. Nil means `noEngine`.
    public static func engine(
        for language: DictationLanguage, ultra: SpeechEngineState, v2: SpeechEngineState,
        appleLanguages: Set<DictationLanguage>
    ) -> SpeechEngineID? {
        let apple: SpeechEngineID? = appleLanguages.contains(language) ? .appleSpeech : nil
        switch language {
        case .en:
            if ultra == .ready { return .ultra }
            if v2 == .ready { return .parakeetV2 }
            return apple
        case .de, .fr, .es, .pt, .it:
            return ultra == .ready ? .ultra : apple
        case .ja, .zh:
            return apple
        default:
            return ultra == .ready ? .ultra : nil
        }
    }

    /// The engine this status would route `language` to; an engine missing from `engines` counts as not installed.
    public func engine(for language: DictationLanguage) -> SpeechEngineID? {
        engine(for: language, preferred: nil)
    }

    /// The engine for `language` when the user has pinned `preferred`. The pin is used only when that engine can
    /// serve the language now; otherwise the automatic table applies, so a pin never leaves a language with no engine
    /// that the automatic table could still serve.
    public func engine(for language: DictationLanguage, preferred: SpeechEngineID?) -> SpeechEngineID? {
        Self.engine(
            for: language, preferred: preferred, ultra: engines[.ultra] ?? .notInstalled,
            v2: engines[.parakeetV2] ?? .notInstalled, appleLanguages: Set(appleLanguages))
    }

    /// Whether `engine` can take a session in `language` with these states. Ultra must be ready and cover the
    /// language, v2 must be ready and the language English, and Apple must already have that language installed.
    public static func canServe(
        _ engine: SpeechEngineID, language: DictationLanguage, ultra: SpeechEngineState, v2: SpeechEngineState,
        appleLanguages: Set<DictationLanguage>
    ) -> Bool {
        switch engine {
        case .ultra: language.isUltraLanguage && ultra == .ready
        case .parakeetV2: language == .en && v2 == .ready
        case .appleSpeech: appleLanguages.contains(language)
        }
    }

    /// `preferred` when `canServe` says it can take the language, otherwise the automatic table.
    public static func engine(
        for language: DictationLanguage, preferred: SpeechEngineID?, ultra: SpeechEngineState,
        v2: SpeechEngineState, appleLanguages: Set<DictationLanguage>
    ) -> SpeechEngineID? {
        if let preferred,
            canServe(preferred, language: language, ultra: ultra, v2: v2, appleLanguages: appleLanguages)
        {
            return preferred
        }
        return engine(for: language, ultra: ultra, v2: v2, appleLanguages: appleLanguages)
    }

    /// Whether a session in `language` would start now (add-permissions-onboarding D3).
    public func canServe(_ language: DictationLanguage) -> Bool { engine(for: language) != nil }

    /// A speech engine is loading.
    public var isLoading: Bool { engines.values.contains(.loading) }
}

/// Which client owns a speech session. Dictation and always-on may run together; each kind has at most one open
/// session (add-speech-service D2; always-on live jobs use `AneScheduler.alwaysOnLive`).
public enum SpeechSessionKind: String, Codable, Sendable, Equatable {
    case dictation
    case alwaysOn
    /// A retry or crash-recovery pass over stored audio (add-dictation-history D9). It has its own slot, so it never
    /// replaces a live dictation and the next key press never cancels it.
    case history
    /// A model self-test over the fixed sample sentence (add-model-self-test D5). It has its own slot, so it never
    /// replaces a dictation or a history pass, and its time stays out of `endOfSpeechToText` and `historyPass`.
    case selfTest
    /// Live captions and speech flags for one meeting track (add-meeting-capture D7, D9). Each track has its own
    /// session, so two may be open at once; replies come from `appendAudioForUpdate`.
    case meetingLive
    /// The post-meeting batch pass over one stored track (add-meeting-capture D11); finished with
    /// `finishMeetingSession`.
    case meetingRepass
}

/// A span of a session's timeline in milliseconds, start inclusive, end exclusive (add-meeting-capture D7).
public struct MeetingTimeRange: Codable, Sendable, Equatable {
    public var startMilliseconds: Int
    public var endMilliseconds: Int

    public init(startMilliseconds: Int, endMilliseconds: Int) {
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
    }
}

/// The argument of `beginSession`.
public struct SpeechSessionRequest: Codable, Sendable, Equatable {
    public var sessionID: UUID
    public var language: DictationLanguage
    /// Defaults to dictation so older clients that omit `kind` keep working.
    public var kind: SpeechSessionKind
    /// Nil is Automatic. A pin the service cannot serve falls back to the automatic table.
    public var preferredEngine: SpeechEngineID?
    /// The meeting track of a `meetingLive` or `meetingRepass` session; nil for other kinds.
    public var track: MeetingTrack?
    /// True when a repass of the Me track receives the Others track through `appendMeetingReference` for echo
    /// removal (add-meeting-capture D10).
    public var echoReference: Bool?
    /// The Me track's spans captured on speakers, which the repass runs through echo removal.
    public var speakerRanges: [MeetingTimeRange]?
    /// The spans where bleed gating was on; the repass transcribes only speech windows inside them.
    public var gatedRanges: [MeetingTimeRange]?
    /// Asks a `history` session for word times (add-transcript-player D4). The service ignores it on `dictation` and
    /// `alwaysOn` sessions, so their path and reply never change. An older payload without it decodes as false.
    public var wordTimes: Bool
    /// Asks a `meetingRepass` session to tell the track's speakers apart (add-meeting-speakers D4, D11). The app sets
    /// it only for a meeting whose `compares_voices` is set; the service ignores it on other kinds and returns no
    /// speakers when the model is not installed. Nil from an older client.
    public var separateSpeakers: Bool?

    public init(
        sessionID: UUID, language: DictationLanguage, kind: SpeechSessionKind = .dictation,
        preferredEngine: SpeechEngineID? = nil, wordTimes: Bool = false, track: MeetingTrack? = nil,
        echoReference: Bool? = nil, speakerRanges: [MeetingTimeRange]? = nil, gatedRanges: [MeetingTimeRange]? = nil,
        separateSpeakers: Bool? = nil
    ) {
        self.sessionID = sessionID
        self.language = language
        self.kind = kind
        self.preferredEngine = preferredEngine
        self.track = track
        self.echoReference = echoReference
        self.speakerRanges = speakerRanges
        self.gatedRanges = gatedRanges
        self.wordTimes = wordTimes
        self.separateSpeakers = separateSpeakers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(UUID.self, forKey: .sessionID)
        language = try container.decode(DictationLanguage.self, forKey: .language)
        kind = try container.decodeIfPresent(SpeechSessionKind.self, forKey: .kind) ?? .dictation
        preferredEngine = try container.decodeIfPresent(SpeechEngineID.self, forKey: .preferredEngine)
        track = try container.decodeIfPresent(MeetingTrack.self, forKey: .track)
        echoReference = try container.decodeIfPresent(Bool.self, forKey: .echoReference)
        speakerRanges = try container.decodeIfPresent([MeetingTimeRange].self, forKey: .speakerRanges)
        gatedRanges = try container.decodeIfPresent([MeetingTimeRange].self, forKey: .gatedRanges)
        wordTimes = try container.decodeIfPresent(Bool.self, forKey: .wordTimes) ?? false
        separateSpeakers = try container.decodeIfPresent(Bool.self, forKey: .separateSpeakers)
    }
}

/// One recognized word with its time in the recording (add-transcript-player D4). Only a `history` session that
/// asked for `wordTimes` returns these; they carry the words the transcript text already exposes and never reach a log.
public struct TranscriptWord: Codable, Sendable, Equatable, Hashable {
    public var text: String
    public var startMilliseconds: Int
    public var endMilliseconds: Int

    public init(text: String, startMilliseconds: Int, endMilliseconds: Int) {
        self.text = text
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
    }
}

/// The reply to `beginSession`.
public enum SessionStartOutcome: Codable, Sendable, Equatable {
    case started(SpeechEngineID)
    case failed(SpeechServiceError)
}

/// Which path produced a transcript: one batch pass, or the sliding window after 15 s.
public enum TranscriptionMode: String, Codable, Sendable, Equatable {
    case batch, slidingWindow
}

/// One word the CTC spotter replaced in a transcript (add-personalization D6): the ASR's span and the boosted term.
public struct BoostReplacement: Codable, Sendable, Equatable {
    public var original: String
    public var replacement: String

    public init(original: String, replacement: String) {
        self.original = original
        self.replacement = replacement
    }
}

/// A finished session's text and the numbers the latency log needs.
public struct Transcript: Codable, Sendable, Equatable {
    public var text: String
    public var engine: SpeechEngineID
    public var language: DictationLanguage
    public var mode: TranscriptionMode
    public var audioMilliseconds: Int
    public var decodeMilliseconds: Int
    /// What word boosting changed; nil when the session had no boost vocabulary or an older service replied (the
    /// synthesized decoder reads an optional with `decodeIfPresent`).
    public var boostReplacements: [BoostReplacement]?
    /// Speech time in milliseconds (`SpeechTime`, add-speech-timing D1); nil when the engine has no token times
    /// (Apple `SpeechTranscriber`), the pass had no tokens, or an older service replied.
    public var speechMilliseconds: Int?
    /// The timed words of a `history` session that asked for `wordTimes` (add-transcript-player D4); nil otherwise,
    /// and nil from an older service.
    public var words: [TranscriptWord]?

    public init(
        text: String, engine: SpeechEngineID, language: DictationLanguage, mode: TranscriptionMode,
        audioMilliseconds: Int, decodeMilliseconds: Int, boostReplacements: [BoostReplacement]? = nil,
        speechMilliseconds: Int? = nil, words: [TranscriptWord]? = nil
    ) {
        self.text = text
        self.engine = engine
        self.language = language
        self.mode = mode
        self.audioMilliseconds = audioMilliseconds
        self.decodeMilliseconds = decodeMilliseconds
        self.boostReplacements = boostReplacements
        self.speechMilliseconds = speechMilliseconds
        self.words = words
    }
}

/// The argument of `setVocabulary`: one session's boost terms, ASCII folds only (add-personalization D6).
public struct BoostVocabularyRequest: Codable, Sendable, Equatable {
    public var sessionID: UUID
    public var terms: [BoostTerm]

    public init(sessionID: UUID, terms: [BoostTerm]) {
        self.sessionID = sessionID
        self.terms = terms
    }
}

/// The reply to `finishSession`.
public enum TranscriptionOutcome: Codable, Sendable, Equatable {
    case transcribed(Transcript)
    case failed(SpeechServiceError)
}

/// One transcribed stretch of a meeting track, with times on the session timeline (add-meeting-capture D7). Live
/// updates carry confirmed segments; a `MeetingTranscript` carries the final ones. `gated` marks text transcribed only
/// from voice-detected windows because bleed gating was on.
public struct LiveTranscriptSegment: Codable, Sendable, Equatable {
    public var startMilliseconds: Int
    public var endMilliseconds: Int
    public var text: String
    public var gated: Bool
    /// The segment's speaker, an index into `MeetingTranscript.speakers` (add-meeting-speakers D4); nil when no speaker
    /// was placed, on live updates, and from an older service.
    public var speaker: Int?

    public init(startMilliseconds: Int, endMilliseconds: Int, text: String, gated: Bool = false, speaker: Int? = nil) {
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.text = text
        self.gated = gated
        self.speaker = speaker
    }
}

/// One speaker a meeting pass told apart (add-meeting-speakers D4, D12): only how long they spoke. No voice summary
/// ever crosses XPC.
public struct SeparatedSpeaker: Codable, Sendable, Equatable {
    public var speechMilliseconds: Int

    public init(speechMilliseconds: Int) {
        self.speechMilliseconds = speechMilliseconds
    }
}

/// The reply to `appendAudioForUpdate` for a live session: segments confirmed since the last reply, the current
/// volatile tail (shown, never stored), and one speech flag per 256 ms voice-detector window completed since the last
/// reply (empty when the detector is not installed).
public struct LiveTranscriptUpdate: Codable, Sendable, Equatable {
    public var confirmed: [LiveTranscriptSegment]
    public var volatile: String
    public var speech: [Bool]
    /// The latest stretch of the session transcribed without a hole, in session milliseconds (add-notch-meetings D13).
    /// Every word that starts in it was confirmed, in this reply or an earlier one, and the volatile words start after
    /// it. Empty before the first window and right after one that failed.
    public var transcribed: Range<Int>
    /// When the first volatile word began, in session milliseconds; nil without one (add-notch-meetings D13).
    public var volatileStartMilliseconds: Int?

    public init(
        confirmed: [LiveTranscriptSegment], volatile: String, speech: [Bool], transcribed: Range<Int> = 0..<0,
        volatileStartMilliseconds: Int? = nil
    ) {
        self.confirmed = confirmed
        self.volatile = volatile
        self.speech = speech
        self.transcribed = transcribed
        self.volatileStartMilliseconds = volatileStartMilliseconds
    }
}

/// The reply to `appendAudioForUpdate`.
public enum LiveUpdateOutcome: Codable, Sendable, Equatable {
    case updated(LiveTranscriptUpdate)
    case failed(SpeechServiceError)
}

/// What `finishMeetingSession` returns: a repass session's final segments, or a live session's last window.
/// `echoNotRemoved` is true when a repass asked for echo removal and the canceller was not installed.
public struct MeetingTranscript: Codable, Sendable, Equatable {
    public var segments: [LiveTranscriptSegment]
    public var engine: SpeechEngineID
    public var audioMilliseconds: Int
    public var decodeMilliseconds: Int
    public var echoNotRemoved: Bool
    /// The speakers told apart, in order of first speech (add-meeting-speakers D4); nil when separation did not run
    /// (not asked, no model, a failure, a track over 4 hours) or an older service replied. Each segment's `speaker`
    /// indexes it.
    public var speakers: [SeparatedSpeaker]?

    public init(
        segments: [LiveTranscriptSegment], engine: SpeechEngineID, audioMilliseconds: Int, decodeMilliseconds: Int,
        echoNotRemoved: Bool = false, speakers: [SeparatedSpeaker]? = nil
    ) {
        self.segments = segments
        self.engine = engine
        self.audioMilliseconds = audioMilliseconds
        self.decodeMilliseconds = decodeMilliseconds
        self.echoNotRemoved = echoNotRemoved
        self.speakers = speakers
    }
}

/// A failed meeting pass: the service error and how far into the track the pass got, which the meeting stores as
/// `final_stopped_ms` (add-meeting-capture D11).
public struct MeetingPassFailure: Error, Codable, Sendable, Equatable {
    public var error: SpeechServiceError
    public var stoppedMilliseconds: Int

    public init(error: SpeechServiceError, stoppedMilliseconds: Int) {
        self.error = error
        self.stoppedMilliseconds = stoppedMilliseconds
    }
}

/// The reply to `finishMeetingSession`.
public enum MeetingTranscriptOutcome: Codable, Sendable, Equatable {
    case transcribed(MeetingTranscript)
    case failed(MeetingPassFailure)
}

/// Failures the speech service reports in a reply.
public enum SpeechServiceError: Error, Codable, Sendable, Equatable {
    /// Nothing can serve that language now.
    case noEngine(DictationLanguage)
    case sessionNotFound
    case invalidAudio
    case engineFailed(description: String)
}

/// A value that crosses XPC as JSON `Data`, like `PingReply`.
public protocol SpeechJSONMessage: Codable {}

extension SpeechJSONMessage {
    public func jsonData() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public init(jsonData: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: jsonData)
    }
}

extension SpeechServiceStatus: SpeechJSONMessage {}
extension SpeechSessionRequest: SpeechJSONMessage {}
extension SessionStartOutcome: SpeechJSONMessage {}
extension TranscriptionOutcome: SpeechJSONMessage {}
extension LiveTranscriptUpdate: SpeechJSONMessage {}
extension LiveUpdateOutcome: SpeechJSONMessage {}
extension MeetingTranscript: SpeechJSONMessage {}
extension MeetingTranscriptOutcome: SpeechJSONMessage {}
extension BoostVocabularyRequest: SpeechJSONMessage {}

/// The speech service's interface (add-speech-service D2). It inherits `ping`, so the launch diagnostic still works.
@objc(HaloSpeechServiceXPC) public protocol HaloSpeechServiceXPC: HaloServiceXPC {
    /// Starts loading what is not loaded yet; replies `SpeechServiceStatus` at once.
    func prepare(withReply reply: @escaping @Sendable (Data) -> Void)
    /// Replies `SpeechServiceStatus`, the same payload as `prepare`, and starts nothing: a model that is not
    /// installed or failed keeps that state, where `prepare` would mark it loading again (QA DIAG-5,
    /// add-model-self-test D2 step 2).
    func status(withReply reply: @escaping @Sendable (Data) -> Void)
    /// One way. `language` is a `DictationLanguage` raw value. `preferredEngine` is a `SpeechEngineID` raw value,
    /// or empty for Automatic.
    func prewarm(language: String, preferredEngine: String)
    /// `request` is a `SpeechSessionRequest`; replies `SessionStartOutcome`.
    func beginSession(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    /// One way; `samples` is `SpeechAudioFormat` PCM.
    func appendAudio(sessionID: String, samples: Data)
    /// Replies `TranscriptionOutcome`.
    func finishSession(sessionID: String, withReply reply: @escaping @Sendable (Data) -> Void)
    /// One way.
    func cancelSession(sessionID: String)
    /// Appends `SpeechAudioFormat` PCM to a live session and replies `LiveUpdateOutcome`; routed by the session's
    /// kind (add-meeting-capture D7). The app calls it once a second per track, so the reply is the caption pull.
    func appendAudioForUpdate(sessionID: String, samples: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    /// One way: Others-track PCM for a `meetingRepass` session opened with `echoReference`, aligned sample for sample
    /// with the Me samples sent through `appendAudio`.
    func appendMeetingReference(sessionID: String, samples: Data)
    /// One way: turns bleed gating of a live Me session on or off.
    func setMeetingGate(sessionID: String, on: Bool)
    /// Ends a meeting session and replies `MeetingTranscriptOutcome`: a repass's final segments, or a live session's
    /// remaining window.
    func finishMeetingSession(sessionID: String, withReply reply: @escaping @Sendable (Data) -> Void)
    /// One way; `request` is a `BoostVocabularyRequest`. Ignored for an unknown or finishing session.
    func setVocabulary(_ request: Data)
    /// One way: loads the boosting model when `enabled` (the user has a dictionary), unloads it otherwise.
    func prepareBoosting(enabled: Bool)
    /// `request` is a `CleanupModelRequest`; replies `CleanupModelReply` (add-dictation-cleanup D2).
    func cleanup(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}
