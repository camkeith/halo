import Foundation
import HaloCore
import Testing

/// The speech time rule (add-speech-timing D1, spec "Speech time rule").
@Suite struct SpeechMillisecondsTests {
    @Test func anEmptyListIsNil() {
        #expect(SpeechTime.milliseconds(tokenStarts: []) == nil)
    }

    @Test func oneTokenIsOneFrame() {
        #expect(SpeechTime.milliseconds(tokenStarts: [0.0]) == 80)
    }

    @Test func aGapUnderOneSecondIsBridged() {
        #expect(SpeechTime.milliseconds(tokenStarts: [0.0, 0.98]) == 1_060)
    }

    @Test func aGapOfOneSecondIsExcluded() {
        #expect(SpeechTime.milliseconds(tokenStarts: [0.0, 1.08]) == 160)
    }

    @Test func runsAreSummed() {
        #expect(SpeechTime.milliseconds(tokenStarts: [0.0, 0.4, 2.0]) == 560)
    }

    @Test func orderDoesNotMatter() {
        #expect(SpeechTime.milliseconds(tokenStarts: [2.0, 0.0, 0.4]) == 560)
    }

    @Test func repeatsCountOnce() {
        #expect(SpeechTime.milliseconds(tokenStarts: [0.0, 0.4, 0.4, 0.0]) == 480)
    }

    @Test func overlappingFramesMerge() {
        #expect(SpeechTime.milliseconds(tokenStarts: [0.0, 0.04]) == 120)
    }

    @Test func aLongRunIsExact() {
        let starts = (0..<300).map { Double($0) * 0.1 }
        #expect(SpeechTime.milliseconds(tokenStarts: starts) == 29_980)
    }

    @Test func unusableOnsetsAreIgnored() {
        let unusable: [Double] = [
            .nan, .infinity, -.infinity, .greatestFiniteMagnitude, -.greatestFiniteMagnitude, -0.5,
        ]
        #expect(SpeechTime.milliseconds(tokenStarts: unusable) == nil)
        #expect(SpeechTime.milliseconds(tokenStarts: unusable + [0, 0.4]) == 480)
    }

    @Test func widelySeparatedRunsOnlySumTheirLengths() throws {
        let far = Double(Int.max - 2_048) / 1_000
        let farMilliseconds = try #require(Int(exactly: (far * 1_000).rounded()))
        try #require(farMilliseconds > Int.max - 3_000)
        #expect(SpeechTime.milliseconds(tokenStarts: [0, 1, 2, 3, far]) == 3_160)
    }

    @Test func theConstantsAreTheDecidedOnes() {
        #expect(SpeechTime.frameMilliseconds == 80)
        #expect(SpeechTime.bridgeMilliseconds == 1_000)
    }
}

/// `Transcript.speechMilliseconds` on the wire (spec "Transcript carries speech time").
@Suite struct SpeechTimingContractTests {
    private static func transcript(_ speech: Int?) -> Transcript {
        Transcript(
            text: "hello", engine: .ultra, language: .en, mode: .batch, audioMilliseconds: 6_400,
            decodeMilliseconds: 52, speechMilliseconds: speech)
    }

    private static func object(_ transcript: Transcript) throws -> [String: Any] {
        let data = try JSONEncoder().encode(transcript)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func anOlderPayloadDecodesWithNil() throws {
        let json =
            #"{"text":"hi","engine":"ultra","language":"en","mode":"batch","#
            + #""audioMilliseconds":1,"decodeMilliseconds":2}"#
        let old = try JSONDecoder().decode(Transcript.self, from: Data(json.utf8))
        #expect(old.speechMilliseconds == nil)
        #expect(old.text == "hi")
    }

    @Test func aValueRoundTrips() throws {
        let value = Self.transcript(4_200)
        let decoded = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
        #expect(decoded.speechMilliseconds == 4_200)
    }

    @Test func nilRoundTrips() throws {
        let value = Self.transcript(nil)
        let decoded = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
        #expect(decoded.speechMilliseconds == nil)
    }

    @Test func theValueIsAnIntegerAndTheOnlyNewKey() throws {
        let previous = Set(try Self.object(Self.transcript(nil)).keys)
        let encoded = try Self.object(Self.transcript(4_200))
        #expect(Set(encoded.keys) == previous.union(["speechMilliseconds"]))
        let number = try #require(encoded["speechMilliseconds"] as? NSNumber)
        #expect(CFNumberIsFloatType(number) == false)
        #expect(number.intValue == 4_200)
        let text = String(decoding: try JSONEncoder().encode(Self.transcript(4_200)), as: UTF8.self)
        #expect(text.contains(#""speechMilliseconds":4200"#))
    }
}
