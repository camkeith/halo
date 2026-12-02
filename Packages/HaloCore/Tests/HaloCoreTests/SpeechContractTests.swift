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
        try Self.roundTrip(
            SpeechServiceStatus(
                engines: [.ultra: .ready, .parakeetV2: .notInstalled, .appleSpeech: .failed(description: "y")],
                appleLanguages: [.en, .ja]))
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
