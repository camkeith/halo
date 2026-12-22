import Foundation
import HaloCore
import Testing

@Suite struct SpeechContractTests {
    private static func roundTrip<T: Codable & Equatable>(_ value: T) throws {
        let decoded = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
    }

    private static let transcript = Transcript(
        text: "hello", engine: .ultra, language: .en, mode: .slidingWindow, audioMilliseconds: 6_400,
        decodeMilliseconds: 52)

    private static let errors: [SpeechServiceError] = [
        .noEngine(.ja), .sessionNotFound, .invalidAudio, .engineFailed(description: "x"),
    ]

    @Test func everyTypeRoundTripsThroughJSON() throws {
        for language in DictationLanguage.allCases { try Self.roundTrip(language) }
        for engine in SpeechEngineID.allCases { try Self.roundTrip(engine) }
        for state in [SpeechEngineState.notInstalled, .loading, .ready, .failed(description: "bad")] {
            try Self.roundTrip(state)
        }
        try Self.roundTrip(TranscriptionMode.batch)
        try Self.roundTrip(TranscriptionMode.slidingWindow)
        try Self.roundTrip(Self.transcript)
        for error in Self.errors {
            try Self.roundTrip(error)
            try Self.roundTrip(SessionStartOutcome.failed(error))
            try Self.roundTrip(TranscriptionOutcome.failed(error))
        }
        try Self.roundTrip(SessionStartOutcome.started(.appleSpeech))
        try Self.roundTrip(TranscriptionOutcome.transcribed(Self.transcript))
        try Self.roundTrip(SpeechSessionRequest(sessionID: UUID(), language: .de))
        try Self.roundTrip(SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .alwaysOn))
        let legacy = #"{"sessionID":"00000000-0000-0000-0000-000000000001","language":"en"}"#
        let decoded = try SpeechSessionRequest(jsonData: Data(legacy.utf8))
        #expect(decoded.kind == .dictation)
        #expect(decoded.language == .en)
        try Self.roundTrip(
            SpeechServiceStatus(
                engines: [.ultra: .ready, .parakeetV2: .notInstalled, .appleSpeech: .failed(description: "y")],
                appleLanguages: [.en, .ja], cleanup: .failed(description: "z")))
    }

    @Test func historyKindRoundTripsAndAMissingKindIsDictation() throws {
        let request = SpeechSessionRequest(
            sessionID: UUID(), language: .en, kind: .history, preferredEngine: .parakeetV2)
        #expect(try SpeechSessionRequest(jsonData: request.jsonData()) == request)
        #expect(try SpeechSessionRequest(jsonData: request.jsonData()).kind == .history)
        let legacy = #"{"sessionID":"00000000-0000-0000-0000-000000000002","language":"de"}"#
        #expect(try SpeechSessionRequest(jsonData: Data(legacy.utf8)).kind == .dictation)
    }

    /// Spec "Older request still decodes" (add-meeting-capture, meeting-transcription).
    @Test func olderRequestDecodesWithoutTheMeetingFields() throws {
        let legacy =
            #"{"sessionID":"00000000-0000-0000-0000-000000000003","language":"en","kind":"history","preferredEngine":"ultra"}"#
        let decoded = try SpeechSessionRequest(jsonData: Data(legacy.utf8))
        #expect(decoded.kind == .history)
        #expect(decoded.preferredEngine == .ultra)
        #expect(decoded.track == nil)
        #expect(decoded.echoReference == nil)
        #expect(decoded.speakerRanges == nil)
        #expect(decoded.gatedRanges == nil)
    }

    @Test func meetingRequestRoundTrips() throws {
        let request = SpeechSessionRequest(
            sessionID: UUID(), language: .de, kind: .meetingRepass, track: .me, echoReference: true,
            speakerRanges: [MeetingTimeRange(startMilliseconds: 120_000, endMilliseconds: 480_000)],
            gatedRanges: [MeetingTimeRange(startMilliseconds: 200_000, endMilliseconds: 260_000)])
        #expect(try SpeechSessionRequest(jsonData: request.jsonData()) == request)
        let live = SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .meetingLive, track: .others)
        #expect(try SpeechSessionRequest(jsonData: live.jsonData()) == live)
        #expect(SpeechSessionKind(rawValue: "meetingLive") == .meetingLive)
        #expect(SpeechSessionKind(rawValue: "meetingRepass") == .meetingRepass)
    }

    /// Spec "Round trip": two segments and four speech flags.
    @Test func liveUpdateRoundTrips() throws {
        let update = LiveTranscriptUpdate(
            confirmed: [
                LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 4_480, text: "first"),
                LiveTranscriptSegment(startMilliseconds: 4_480, endMilliseconds: 11_000, text: "second", gated: true),
            ],
            volatile: "tail", speech: [true, false, true, true], transcribed: 0..<11_000,
            volatileStartMilliseconds: 11_400)
        #expect(try LiveTranscriptUpdate(jsonData: update.jsonData()) == update)
        for outcome in [LiveUpdateOutcome.updated(update), .failed(.sessionNotFound)] {
            #expect(try LiveUpdateOutcome(jsonData: outcome.jsonData()) == outcome)
        }
    }

    @Test func meetingTranscriptOutcomesRoundTrip() throws {
        let transcript = MeetingTranscript(
            segments: [LiveTranscriptSegment(startMilliseconds: 30_000, endMilliseconds: 31_200, text: "final")],
            engine: .appleSpeech, audioMilliseconds: 75_000, decodeMilliseconds: 180, echoNotRemoved: true)
        let outcomes: [MeetingTranscriptOutcome] = [
            .transcribed(transcript),
            .failed(MeetingPassFailure(error: .engineFailed(description: "x"), stoppedMilliseconds: 1_122_000)),
        ]
        for outcome in outcomes {
            #expect(try MeetingTranscriptOutcome(jsonData: outcome.jsonData()) == outcome)
        }
    }

    /// add-meeting-speakers 1.3: the speaker fields round-trip, and payloads without them decode as nil.
    @Test func speakerFieldsAreOptionalAndRoundTrip() throws {
        let legacyRequest =
            #"{"sessionID":"00000000-0000-0000-0000-000000000004","language":"en","kind":"meetingRepass","track":"others"}"#
        #expect(try SpeechSessionRequest(jsonData: Data(legacyRequest.utf8)).separateSpeakers == nil)
        let request = SpeechSessionRequest(
            sessionID: UUID(), language: .en, kind: .meetingRepass, track: .others, separateSpeakers: true)
        #expect(try SpeechSessionRequest(jsonData: request.jsonData()) == request)
        #expect(try SpeechSessionRequest(jsonData: request.jsonData()).separateSpeakers == true)

        let legacySegment = #"{"startMilliseconds":0,"endMilliseconds":900,"text":"hi","gated":false}"#
        #expect(try JSONDecoder().decode(LiveTranscriptSegment.self, from: Data(legacySegment.utf8)).speaker == nil)
        let legacyTranscript =
            #"{"segments":[\#(legacySegment)],"engine":"ultra","audioMilliseconds":900,"decodeMilliseconds":4,"echoNotRemoved":false}"#
        let old = try JSONDecoder().decode(MeetingTranscript.self, from: Data(legacyTranscript.utf8))
        #expect(old.speakers == nil)
        #expect(old.segments.map(\.speaker) == [nil])

        let separated = MeetingTranscript(
            segments: [
                LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 900, text: "Hi", speaker: 0),
                LiveTranscriptSegment(startMilliseconds: 900, endMilliseconds: 1_800, text: "Yes.", speaker: 1),
                LiveTranscriptSegment(startMilliseconds: 1_800, endMilliseconds: 2_000, text: "Mm"),
            ],
            engine: .ultra, audioMilliseconds: 2_000, decodeMilliseconds: 9,
            speakers: [SeparatedSpeaker(speechMilliseconds: 900), SeparatedSpeaker(speechMilliseconds: 900)])
        try Self.roundTrip(separated)
        try Self.roundTrip(MeetingTranscriptOutcome.transcribed(separated))
    }

    @Test("selfTest request round trip") func selfTestRequestRoundTrip() throws {
        let request = SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .selfTest, preferredEngine: .ultra)
        let decoded = try SpeechSessionRequest(jsonData: request.jsonData())
        #expect(decoded == request)
        #expect(decoded.kind == .selfTest)
        #expect(SpeechSessionKind(rawValue: "selfTest") == .selfTest)
        let legacy = #"{"sessionID":"00000000-0000-0000-0000-000000000003","language":"en"}"#
        #expect(try SpeechSessionRequest(jsonData: Data(legacy.utf8)).kind == .dictation)
    }

    @Test("status reply round trip") func statusReplyRoundTrip() throws {
        let status = SpeechServiceStatus(
            engines: [.ultra: .failed(description: "load"), .parakeetV2: .loading, .appleSpeech: .ready],
            appleLanguages: [.en], cleanup: .ready)
        #expect(try SpeechServiceStatus(jsonData: status.jsonData()) == status)
    }

    @Test func wordTimesAreOptInAndOlderPayloadsDecode() throws {
        let legacy = #"{"sessionID":"00000000-0000-0000-0000-000000000003","language":"en","kind":"history"}"#
        #expect(try SpeechSessionRequest(jsonData: Data(legacy.utf8)).wordTimes == false)
        let request = SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .history, wordTimes: true)
        #expect(try SpeechSessionRequest(jsonData: request.jsonData()) == request)
        #expect(try SpeechSessionRequest(jsonData: request.jsonData()).wordTimes)

        let oldTranscript = try JSONEncoder().encode(Self.transcript)
        #expect(try JSONDecoder().decode(Transcript.self, from: oldTranscript).words == nil)
        var timed = Self.transcript
        timed.words = [
            TranscriptWord(text: "hello", startMilliseconds: 120, endMilliseconds: 480),
            TranscriptWord(text: "there", startMilliseconds: 520, endMilliseconds: 900),
        ]
        try Self.roundTrip(timed)
        try Self.roundTrip(TranscriptionOutcome.transcribed(timed))
    }

    @Test func jsonHelpersRoundTrip() throws {
        let request = SpeechSessionRequest(sessionID: UUID(), language: .zh)
        #expect(try SpeechSessionRequest(jsonData: request.jsonData()) == request)
        let outcome = TranscriptionOutcome.transcribed(Self.transcript)
        #expect(try TranscriptionOutcome(jsonData: outcome.jsonData()) == outcome)
        let start = SessionStartOutcome.failed(.noEngine(.ja))
        #expect(try SessionStartOutcome(jsonData: start.jsonData()) == start)
        let status = SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: [])
        #expect(try SpeechServiceStatus(jsonData: status.jsonData()) == status)
    }

    @Test func boostFieldsDecodeFromOlderPayloads() throws {
        let transcript =
            #"{"text":"hi","engine":"ultra","language":"en","mode":"batch","#
            + #""audioMilliseconds":1,"decodeMilliseconds":2}"#
        let old = try JSONDecoder().decode(Transcript.self, from: Data(transcript.utf8))
        #expect(old.boostReplacements == nil)
        #expect(old.text == "hi")
        let status = #"{"engines":[],"appleLanguages":["en"]}"#
        let decoded = try SpeechServiceStatus(jsonData: Data(status.utf8))
        #expect(decoded.boosting == .notInstalled)
        #expect(decoded.appleLanguages == [.en])
    }

    @Test func boostTypesRoundTrip() throws {
        var transcript = Self.transcript
        transcript.boostReplacements = [BoostReplacement(original: "pee gee vector", replacement: "pgvector")]
        try Self.roundTrip(transcript)
        for boosting in [SpeechEngineState.notInstalled, .loading, .ready, .failed(description: "z")] {
            try Self.roundTrip(SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [], boosting: boosting))
        }
        let request = BoostVocabularyRequest(
            sessionID: UUID(),
            terms: [BoostTerm(text: "Cameron Gallagher", aliases: ["safeer"]), BoostTerm(text: "pgvector")])
        #expect(try BoostVocabularyRequest(jsonData: request.jsonData()) == request)
    }

    @Test func languagesAreTheExplicitList() {
        let expected = [
            "en", "de", "fr", "es", "pt", "it", "nl", "bg", "hr", "cs", "da", "et", "fi", "el", "hu", "lv", "lt",
            "mt", "pl", "ro", "sk", "sl", "sv", "ru", "uk", "ja", "zh",
        ]
        #expect(DictationLanguage.allCases.count == 27)
        #expect(DictationLanguage.allCases.map(\.rawValue) == expected)
        #expect(!DictationLanguage.allCases.contains { $0.rawValue == "auto" })
        #expect(DictationLanguage(rawValue: "auto") == nil)
        #expect(DictationLanguage.allCases.filter { !$0.isUltraLanguage } == [.ja, .zh])
    }

    @Test func pcmRoundTripsExactly() throws {
        let samples: [Float] = [0, 1, -1.5, .pi]
        let data = SpeechAudioFormat.data(from: samples)
        #expect(data.count == 16)
        #expect(try SpeechAudioFormat.samples(from: data) == samples)
        #expect(SpeechAudioFormat.sampleRate == 16_000)
    }

    @Test func pcmIsLittleEndianFloat32() {
        #expect(Array(SpeechAudioFormat.data(from: [1])) == [0x00, 0x00, 0x80, 0x3F])
    }

    @Test func partialSampleThrowsInvalidAudio() {
        #expect(throws: SpeechServiceError.invalidAudio) {
            try SpeechAudioFormat.samples(from: Data(count: 6))
        }
    }
}

/// The engine routing table (add-speech-service D4), moved here from `HaloML`'s `SpeechRouting`
/// (add-permissions-onboarding D3), and `canServe`.
@Suite struct SpeechRoutingTableTests {
    private let failed = SpeechEngineState.failed(description: "x")
    private let allApple = Set(DictationLanguage.allCases)

    private func route(
        _ language: DictationLanguage, ultra: SpeechEngineState, v2: SpeechEngineState = .notInstalled,
        apple: Set<DictationLanguage> = []
    ) -> SpeechEngineID? {
        SpeechServiceStatus.engine(for: language, ultra: ultra, v2: v2, appleLanguages: apple)
    }

    private func status(
        ultra: SpeechEngineState? = nil, v2: SpeechEngineState? = nil, apple: [DictationLanguage]
    ) -> SpeechServiceStatus {
        var engines: [SpeechEngineID: SpeechEngineState] = [:]
        engines[.ultra] = ultra
        engines[.parakeetV2] = v2
        return SpeechServiceStatus(engines: engines, appleLanguages: apple)
    }

    @Test func aPinIsUsedOnlyWhenThatEngineCanServe() {
        let pinned = SpeechServiceStatus.engine(
            for: .en, preferred: .parakeetV2, ultra: .ready, v2: .ready, appleLanguages: [.en])
        #expect(pinned == .parakeetV2)
        let fallback = SpeechServiceStatus.engine(
            for: .de, preferred: .parakeetV2, ultra: .ready, v2: .ready, appleLanguages: [.de])
        #expect(fallback == .ultra)
        let missing = SpeechServiceStatus.engine(
            for: .en, preferred: .parakeetV2, ultra: .ready, v2: .notInstalled, appleLanguages: [.en])
        #expect(missing == .ultra)
        let apple = SpeechServiceStatus.engine(
            for: .ja, preferred: .appleSpeech, ultra: .ready, v2: .ready, appleLanguages: [.ja])
        #expect(apple == .appleSpeech)
        #expect(
            SpeechServiceStatus.canServe(
                .ultra, language: .ja, ultra: .ready, v2: .ready, appleLanguages: [.ja]) == false)
    }

    @Test func englishFallsUltraThenV2ThenAppleThenNothing() {
        #expect(route(.en, ultra: .ready, v2: .ready, apple: [.en]) == .ultra)
        #expect(route(.en, ultra: .loading, v2: .ready, apple: [.en]) == .parakeetV2)
        #expect(route(.en, ultra: failed, v2: .notInstalled, apple: [.en]) == .appleSpeech)
        #expect(route(.en, ultra: .notInstalled, v2: .loading, apple: [.de]) == nil)
    }

    @Test(arguments: [DictationLanguage.de, .fr, .es, .pt, .it])
    func appleBackedLanguagesFallUltraThenApple(_ language: DictationLanguage) {
        #expect(route(language, ultra: .ready, v2: .ready, apple: [language]) == .ultra)
        #expect(route(language, ultra: failed, v2: .ready, apple: [language]) == .appleSpeech)
        #expect(route(language, ultra: .loading, v2: .ready, apple: [.en]) == nil)
    }

    @Test func germanWithUltraFailedGoesToApple() {
        #expect(route(.de, ultra: failed, apple: [.de]) == .appleSpeech)
    }

    @Test func ultraOnlyLanguagesHaveNoFallback() {
        let ultraOnly = DictationLanguage.allCases.filter {
            $0.isUltraLanguage && ![.en, .de, .fr, .es, .pt, .it].contains($0)
        }
        #expect(ultraOnly.count == 19)
        for language in ultraOnly {
            #expect(route(language, ultra: .ready, v2: .ready, apple: allApple) == .ultra)
            #expect(route(language, ultra: .loading, v2: .ready, apple: allApple) == nil)
        }
        #expect(route(.nl, ultra: .loading, v2: .ready, apple: allApple) == nil)
    }

    @Test(arguments: [DictationLanguage.ja, .zh])
    func japaneseAndChineseNeverReachParakeet(_ language: DictationLanguage) {
        #expect(route(language, ultra: .ready, v2: .ready, apple: allApple) == .appleSpeech)
        #expect(route(language, ultra: .ready, v2: .ready, apple: [.en]) == nil)
    }

    @Test func instanceRoutingReadsTheStatus() {
        let current = status(ultra: .loading, v2: .ready, apple: [.en, .ja])
        #expect(current.engine(for: .en) == .parakeetV2)
        #expect(current.engine(for: .ja) == .appleSpeech)
        #expect(current.engine(for: .nl) == nil)
    }

    @Test func canServeFollowsTheTable() {
        #expect(status(ultra: .loading, v2: .notInstalled, apple: [.en]).canServe(.en))
        #expect(!status(ultra: .loading, apple: DictationLanguage.allCases).canServe(.nl))
        #expect(status(ultra: .failed(description: "x"), apple: [.de]).canServe(.de))
        #expect(!status(ultra: .failed(description: "x"), apple: []).canServe(.de))
    }

    @Test func emptyStatusServesNothing() {
        let empty = status(apple: [])
        for language in DictationLanguage.allCases {
            #expect(!empty.canServe(language))
        }
    }
}
