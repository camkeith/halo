import FluidAudio
import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// The sliding window's fold over its updates (add-speech-timing D3), on updates built without a model.
@Suite struct SlidingSpeechTimeTests {
    /// One token per onset, in whole milliseconds.
    static func timings(_ onsets: [Int]) -> [TokenTiming] {
        onsets.map {
            let start = Double($0) / 1_000
            return TokenTiming(token: "w", tokenId: 1, startTime: start, endTime: start + 0.08, confidence: 1)
        }
    }

    static func update(_ onsets: [Int], confirmed: Bool = true) -> SlidingWindowTranscriptionUpdate {
        SlidingWindowTranscriptionUpdate(
            text: "words", isConfirmed: confirmed, confidence: 0.9, timestamp: Date(), tokenTimings: timings(onsets))
    }

    /// 0.0 to 10.8 s and 13.0 to 19.96 s, both at 0.24 s spacing.
    static let first = Array(stride(from: 0, through: 10_800, by: 240))
    static let second = Array(stride(from: 13_000, through: 20_000, by: 240))

    static func seconds(_ onsets: [Int]) -> [Double] { onsets.map { Double($0) / 1_000 } }

    @Test func twoUpdatesGiveTheSpeechTimeOfTheirOnsets() {
        let folded = FluidAudioSlidingSession.fold(
            [Self.update(Self.first), Self.update(Self.second)], boosted: false)
        let expected = SpeechTime.milliseconds(tokenStarts: Self.seconds(Self.first + Self.second))
        #expect(folded.speechMilliseconds == expected)
        // 0 to 10.88 s and 13.0 to 20.04 s: the 2.12 s gap splits the runs.
        #expect(folded.speechMilliseconds == 10_880 + 7_040)
    }

    @Test func aRedecodedWordEarlierCountsOnce() {
        let plain = FluidAudioSlidingSession.fold(
            [Self.update(Self.first), Self.update(Self.second)], boosted: false)
        // The first update's last word (its last two tokens) arrives again 0.16 s (2 frames) earlier.
        let repeated = Self.first.suffix(2).map { $0 - 160 }
        let folded = FluidAudioSlidingSession.fold(
            [Self.update(Self.first), Self.update(repeated + Self.second)], boosted: false)
        #expect(folded.speechMilliseconds == plain.speechMilliseconds)
    }

    @Test func aRedecodedWordLaterAddsAtMostItsJitter() throws {
        let plain = try #require(
            FluidAudioSlidingSession.fold([Self.update(Self.first), Self.update(Self.second)], boosted: false)
                .speechMilliseconds)
        // 0.40 s later: five frames, FluidAudio's `redecodeEmissionJitterFrames`.
        let repeated = Self.first.suffix(2).map { $0 + 400 }
        let folded = try #require(
            FluidAudioSlidingSession.fold(
                [Self.update(Self.first), Self.update(repeated + Self.second)], boosted: false
            ).speechMilliseconds)
        #expect(folded >= plain)
        #expect(folded - plain <= 400)
    }

    @Test func unconfirmedUpdatesCount() {
        let folded = FluidAudioSlidingSession.fold(
            [Self.update(Self.first), Self.update(Self.second, confirmed: false)], boosted: false)
        #expect(folded.speechMilliseconds == 10_880 + 7_040)
        let volatileOnly = FluidAudioSlidingSession.fold([Self.update([0, 400], confirmed: false)], boosted: false)
        #expect(volatileOnly.speechMilliseconds == 480)
    }

    @Test func updatesWithoutTokensHaveNoSpeechTime() {
        #expect(FluidAudioSlidingSession.fold([], boosted: false).speechMilliseconds == nil)
        let empty = FluidAudioSlidingSession.fold([Self.update([]), Self.update([])], boosted: true)
        #expect(empty.speechMilliseconds == nil)
    }

    @Test func replacementsOnlyWhenBoosted() throws {
        let results = try CtcBoostBackendTests.rescoringResults([("neve whether", "bellwether", true)])
        let update = SlidingWindowTranscriptionUpdate(
            text: "check with bellwether", isConfirmed: false, confidence: 0.5, timestamp: Date(),
            tokenTimings: Self.timings([0, 240]), ctcReplacements: results)
        let unboosted = FluidAudioSlidingSession.fold([update], boosted: false)
        #expect(unboosted.replacements == nil)
        #expect(unboosted.speechMilliseconds == 320)
        let boosted = FluidAudioSlidingSession.fold([update], boosted: true)
        #expect(boosted.replacements == [BoostReplacement(original: "neve whether", replacement: "bellwether")])
        #expect(FluidAudioSlidingSession.fold([Self.update([0])], boosted: true).replacements == [])
    }
}
