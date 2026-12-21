import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// Words to speakers and the segmenter's breaks (add-meeting-speakers D4, task 1.5).
@Suite struct SpeakerAlignmentTests {
    /// Words of `duration` ms each, `gap` ms apart, starting at `start`.
    static func words(_ texts: [String], start: Int = 0, duration: Int = 300, gap: Int = 100) -> [TimedWord] {
        texts.enumerated().map { index, text in
            let begin = start + index * (duration + gap)
            return TimedWord(text: text, startMilliseconds: begin, endMilliseconds: begin + duration)
        }
    }

    static func turn(_ speaker: Int, _ start: Int, _ end: Int) -> SpeakerTurn {
        SpeakerTurn(speaker: speaker, start: start, end: end)
    }

    @Test func aChangeInMidSentenceSplitsTheSentence() {
        // "we should go now." : the first two words are speaker 0, the last two speaker 1.
        let words = Self.words(["we", "should", "go", "now."])
        let turns = [Self.turn(0, 0, 750), Self.turn(1, 750, 2_000)]
        let speakers = SpeakerAlignment.speakers(for: words, turns: turns)
        #expect(speakers == [0, 0, 1, 1])
        let segments = MeetingSegmenter.segments(words, gated: false, speakers: speakers)
        #expect(segments.map(\.text) == ["we should", "go now."])
        #expect(segments.map(\.speaker) == [0, 1])
        #expect(segments.map(\.startMilliseconds) == [0, 800])
    }

    @Test func aWordTakesTheTurnItOverlapsMost() {
        // 0..300 overlaps turn 0 by 100 and turn 1 by 200.
        let word = [TimedWord(text: "word", startMilliseconds: 0, endMilliseconds: 300)]
        #expect(SpeakerAlignment.speakers(for: word, turns: [Self.turn(0, -500, 100), Self.turn(1, 100, 900)]) == [1])
        // A tie goes to the earlier turn.
        #expect(SpeakerAlignment.speakers(for: word, turns: [Self.turn(3, 0, 150), Self.turn(4, 150, 300)]) == [3])
    }

    @Test func oneOddWordInsideASentenceTakesItsNeighbours() {
        let words = Self.words(["I", "think", "maybe", "we", "go."])
        // "maybe" (800..1100) sits in a short turn of speaker 1.
        let turns = [Self.turn(0, 0, 800), Self.turn(1, 800, 1_100), Self.turn(0, 1_100, 2_000)]
        #expect(SpeakerAlignment.speakers(for: words, turns: turns) == [0, 0, 0, 0, 0])
    }

    @Test func aOneWordSentenceBetweenTwoTurnsKeepsItsSpeaker() {
        let words = Self.words(["I", "agree.", "Yes.", "Then", "go."])
        let turns = [Self.turn(0, 0, 750), Self.turn(1, 800, 1_100), Self.turn(0, 1_200, 2_000)]
        let speakers = SpeakerAlignment.speakers(for: words, turns: turns)
        #expect(speakers == [0, 0, 1, 0, 0])
        let segments = MeetingSegmenter.segments(words, gated: false, speakers: speakers)
        #expect(segments.map(\.text) == ["I agree.", "Yes.", "Then go."])
        #expect(segments.map(\.speaker) == [0, 1, 0])
    }

    @Test func anOddWordAcrossALongPauseKeepsItsSpeaker() {
        let words = [
            TimedWord(text: "so", startMilliseconds: 0, endMilliseconds: 300),
            TimedWord(text: "right", startMilliseconds: 1_400, endMilliseconds: 1_700),
            TimedWord(text: "ok", startMilliseconds: 1_800, endMilliseconds: 2_000),
        ]
        let turns = [Self.turn(0, 0, 400), Self.turn(1, 1_300, 1_750), Self.turn(0, 1_750, 2_100)]
        #expect(SpeakerAlignment.speakers(for: words, turns: turns) == [0, 1, 0])
    }

    @Test func aGapOverFiveHundredMillisecondsPlacesNoSpeaker() {
        let words = [
            TimedWord(text: "near", startMilliseconds: 1_500, endMilliseconds: 1_800),
            TimedWord(text: "edge", startMilliseconds: 2_500, endMilliseconds: 2_600),
            TimedWord(text: "far", startMilliseconds: 6_000, endMilliseconds: 6_300),
        ]
        // "near" is 500 ms after the turn (inclusive); "edge" 500 ms before the next; "far" 1 s from both.
        let turns = [Self.turn(0, 0, 1_000), Self.turn(1, 3_100, 5_000)]
        #expect(SpeakerAlignment.speakers(for: words, turns: turns) == [0, 1, nil])
        let missed = [TimedWord(text: "late", startMilliseconds: 1_501, endMilliseconds: 1_800)]
        #expect(SpeakerAlignment.speakers(for: missed, turns: [Self.turn(0, 0, 1_000)]) == [nil])
    }

    @Test func aZeroLengthWordInsideATurnIsPlaced() {
        let word = [TimedWord(text: "a", startMilliseconds: 400, endMilliseconds: 400)]
        #expect(SpeakerAlignment.speakers(for: word, turns: [Self.turn(2, 0, 1_000)]) == [2])
    }

    @Test func noTurnsPlaceNoSpeakerAndTheSegmentsStayAsBefore() {
        let words = Self.words(["one", "two.", "three"])
        let speakers = SpeakerAlignment.speakers(for: words, turns: [])
        #expect(speakers == [nil, nil, nil])
        #expect(
            MeetingSegmenter.segments(words, gated: true, speakers: speakers)
                == MeetingSegmenter.segments(words, gated: true))
        #expect(MeetingSegmenter.segments(words, gated: true).map(\.speaker) == [nil, nil])
    }

    @Test func aTurnLongBeforeTheWordIsFoundThroughTheReach() {
        // A long turn that started first still overlaps a word after a later, shorter turn ended.
        let turns = [Self.turn(0, 0, 10_000), Self.turn(1, 1_000, 1_500)]
        let word = [TimedWord(text: "late", startMilliseconds: 8_000, endMilliseconds: 8_300)]
        #expect(SpeakerAlignment.speakers(for: word, turns: turns) == [0])
    }

    @Test func manyWordsAndTurnsAlignInOrder() {
        let words = (0..<20_000).map {
            TimedWord(text: "w", startMilliseconds: $0 * 500, endMilliseconds: $0 * 500 + 300)
        }
        let turns = (0..<2_000).map { Self.turn($0 % 3, $0 * 5_000, $0 * 5_000 + 5_000) }
        let speakers = SpeakerAlignment.speakers(for: words, turns: turns)
        #expect(speakers.count == words.count)
        #expect(speakers[0] == 0 && speakers[10] == 1 && speakers[19_999] == (1_999 % 3))
    }

    // MARK: Segmenter (also used by live captions)

    @Test func cjkSentenceEndsBreakAndJoinWithoutSpaces() {
        let words = Self.words(["今日は", "晴れ。", "明日は", "雨？", "本当", "！", "OK"])
        let segments = MeetingSegmenter.segments(words, gated: false)
        #expect(segments.map(\.text) == ["今日は晴れ。", "明日は雨？", "本当！", "OK"])
        #expect(MeetingSegmenter.join(["Hello", "world.", "日本", "語", "and", "more"]) == "Hello world.日本語and more")
        #expect(MeetingSegmenter.join(["a", "", "b"]) == "a b")
    }

    @Test func latinSegmentsAreUnchanged() {
        let words = [
            TimedWord(text: "Hello", startMilliseconds: 0, endMilliseconds: 300),
            TimedWord(text: "there.", startMilliseconds: 400, endMilliseconds: 700),
            TimedWord(text: "After", startMilliseconds: 800, endMilliseconds: 1_000),
            TimedWord(text: "pause", startMilliseconds: 2_000, endMilliseconds: 2_300),
        ]
        let segments = MeetingSegmenter.segments(words, gated: true)
        #expect(segments.map(\.text) == ["Hello there.", "After", "pause"])
        #expect(segments.allSatisfy { $0.gated && $0.speaker == nil })
        #expect(MeetingSegmenter.groups(words) == [0..<2, 2..<3, 3..<4])
        #expect(MeetingSegmenter.groups([]).isEmpty)
    }
}
