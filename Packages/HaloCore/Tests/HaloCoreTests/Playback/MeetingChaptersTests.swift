import Foundation
import HaloCore
import Testing

@Suite struct MeetingChaptersTests {
    private typealias Point = MeetingChapters.Point
    private typealias Turn = MeetingChapters.Turn
    private static let minute = 60_000

    private static func starts(_ chapters: [MeetingChapter]) -> [Int] { chapters.map(\.startMilliseconds) }
    private static func titles(_ chapters: [MeetingChapter]) -> [String] { chapters.map(\.title) }

    /// Ends meet the next start and the last end is the duration.
    private static func isContiguous(_ chapters: [MeetingChapter], duration: Int) -> Bool {
        guard let first = chapters.first, let last = chapters.last else { return true }
        return first.startMilliseconds == 0 && last.endMilliseconds == duration
            && zip(chapters, chapters.dropFirst()).allSatisfy { $0.endMilliseconds == $1.startMilliseconds }
            && chapters.allSatisfy { $0.endMilliseconds > $0.startMilliseconds }
    }

    // MARK: - From topics (D6)

    @Test func unsortedPointsAreSortedAndContiguous() {
        let duration = 30 * Self.minute
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 20 * Self.minute, title: "Budget"),
                Point(milliseconds: 10_000, title: "Thermal"),
                Point(milliseconds: 9 * Self.minute, title: "Hiring"),
            ], durationMilliseconds: duration)
        #expect(Self.titles(chapters) == ["Thermal", "Hiring", "Budget"])
        #expect(Self.starts(chapters) == [0, 9 * Self.minute, 20 * Self.minute])
        #expect(Self.isContiguous(chapters, duration: duration))
        #expect(chapters.allSatisfy { $0.source == .topic })
        #expect(chapters.map(\.id) == Self.starts(chapters))
    }

    @Test func theSameHeadingTwiceInARowIsOneChapter() {
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "Thermal"),
                Point(milliseconds: 5 * Self.minute, title: "Thermal"),
                Point(milliseconds: 10 * Self.minute, title: "Budget"),
            ], durationMilliseconds: 20 * Self.minute)
        #expect(Self.titles(chapters) == ["Thermal", "Budget"])
        #expect(Self.starts(chapters) == [0, 10 * Self.minute])
    }

    @Test func aTopicThatComesBackIsANewChapterWithTheSameTitle() {
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 4 * Self.minute, title: "Thermal"),
                Point(milliseconds: 12 * Self.minute, title: "Budget"),
                Point(milliseconds: 31 * Self.minute, title: "Thermal"),
            ], durationMilliseconds: 40 * Self.minute)
        #expect(Self.titles(chapters) == ["Start", "Thermal", "Budget", "Thermal"])
        #expect(chapters.first?.source == .start)
        #expect(Self.starts(chapters) == [0, 4 * Self.minute, 12 * Self.minute, 31 * Self.minute])
    }

    @Test func pointsTenSecondsApartKeepOnlyTheFirst() {
        // 10 minutes: the shortest chapter is 20 s.
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "Thermal"),
                Point(milliseconds: 3 * Self.minute, title: "Budget"),
                Point(milliseconds: 3 * Self.minute + 10_000, title: "Hiring"),
                Point(milliseconds: 3 * Self.minute + 19_999, title: "Travel"),
                Point(milliseconds: 3 * Self.minute + 20_000, title: "Launch"),
            ], durationMilliseconds: 10 * Self.minute)
        #expect(Self.titles(chapters) == ["Thermal", "Budget", "Launch"])
    }

    @Test(arguments: [(59_000, false), (60_000, false), (61_000, true)])
    func aTenMinuteMeetingStartsAtZeroUpToSixtySeconds(first: Int, hasStart: Bool) {
        let chapters = MeetingChapters.fromTopics(
            [Point(milliseconds: first, title: "Thermal"), Point(milliseconds: 5 * Self.minute, title: "Budget")],
            durationMilliseconds: 10 * Self.minute)
        if hasStart {
            #expect(Self.titles(chapters) == ["Start", "Thermal", "Budget"])
            #expect(Self.starts(chapters) == [0, first, 5 * Self.minute])
        } else {
            #expect(Self.titles(chapters) == ["Thermal", "Budget"])
            #expect(Self.starts(chapters) == [0, 5 * Self.minute])
        }
    }

    @Test func aSeventyFiveMinuteMeetingUsesTheShortestChapterOfNinetySeconds() {
        let duration = 75 * Self.minute
        let early = MeetingChapters.fromTopics(
            [Point(milliseconds: 80_000, title: "Thermal"), Point(milliseconds: 30 * Self.minute, title: "Budget")],
            durationMilliseconds: duration)
        #expect(Self.titles(early) == ["Thermal", "Budget"])
        #expect(Self.starts(early) == [0, 30 * Self.minute])

        let late = MeetingChapters.fromTopics(
            [Point(milliseconds: 100_000, title: "Thermal"), Point(milliseconds: 30 * Self.minute, title: "Budget")],
            durationMilliseconds: duration)
        #expect(Self.titles(late) == ["Start", "Thermal", "Budget"])
        #expect(Self.starts(late) == [0, 100_000, 30 * Self.minute])
    }

    @Test func aFirstChapterMovedToZeroMeasuresTheShortestChapterFromZero() {
        // 75 minutes: shortest 90 s. The first topic at 80 s begins at 0, so a point at 170 s is 170 s from the start
        // that is shown and is kept, and one at 85 s is dropped.
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 80_000, title: "Thermal"),
                Point(milliseconds: 85_000, title: "Hiring"),
                Point(milliseconds: 170_000, title: "Budget"),
            ], durationMilliseconds: 75 * Self.minute)
        #expect(Self.titles(chapters) == ["Thermal", "Budget"])
        #expect(Self.starts(chapters) == [0, 170_000])
    }

    @Test func onePointGivesNone() {
        for at in [0, 30_000, 5 * Self.minute] {
            #expect(
                MeetingChapters.fromTopics(
                    [Point(milliseconds: at, title: "Thermal")], durationMilliseconds: 10 * Self.minute
                )
                .isEmpty)
        }
        #expect(MeetingChapters.fromTopics([], durationMilliseconds: 10 * Self.minute).isEmpty)
        // Two points with one heading are one topic.
        #expect(
            MeetingChapters.fromTopics(
                [Point(milliseconds: 0, title: "Thermal"), Point(milliseconds: 5 * Self.minute, title: "Thermal")],
                durationMilliseconds: 10 * Self.minute
            ).isEmpty)
    }

    @Test func pointsPastTheEndAndEmptyTitlesAreIgnored() {
        let duration = 10 * Self.minute
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "Thermal"),
                Point(milliseconds: 2 * Self.minute, title: "   "),
                Point(milliseconds: 3 * Self.minute, title: "\u{200B}\u{200D}\u{FEFF}\u{E0041}"),
                Point(milliseconds: 4 * Self.minute, title: " Budget\n"),
                Point(milliseconds: duration, title: "At the end"),
                Point(milliseconds: duration + 1, title: "Past the end"),
            ], durationMilliseconds: duration)
        #expect(Self.titles(chapters) == ["Thermal", "Budget"])
        #expect(Self.isContiguous(chapters, duration: duration))
    }

    @Test func aNegativePointCountsAsTheStart() {
        let chapters = MeetingChapters.fromTopics(
            [Point(milliseconds: -5_000, title: "Thermal"), Point(milliseconds: 4 * Self.minute, title: "Budget")],
            durationMilliseconds: 10 * Self.minute)
        #expect(Self.starts(chapters) == [0, 4 * Self.minute])
    }

    @Test func aDurationOfZeroGivesNone() {
        let points = [Point(milliseconds: 0, title: "Thermal"), Point(milliseconds: 1_000, title: "Budget")]
        #expect(MeetingChapters.fromTopics(points, durationMilliseconds: 0).isEmpty)
        #expect(MeetingChapters.fromTopics(points, durationMilliseconds: -1).isEmpty)
    }

    @Test func duplicatePointsAtOneTimeKeepTheFirstGiven() {
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "Thermal"),
                Point(milliseconds: 4 * Self.minute, title: "Budget"),
                Point(milliseconds: 4 * Self.minute, title: "Hiring"),
                Point(milliseconds: 4 * Self.minute, title: "Budget"),
            ], durationMilliseconds: 10 * Self.minute)
        #expect(Self.titles(chapters) == ["Thermal", "Budget"])
    }

    @Test func manyRandomPointsAlwaysGiveContiguousChapters() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let duration = Int.random(in: 0...(90 * Self.minute), using: &generator)
            let points = (0..<Int.random(in: 0...40, using: &generator)).map { _ in
                Point(
                    milliseconds: Int.random(in: -10_000...(duration + 10_000), using: &generator),
                    title: ["A", "B", "C", "", " "].randomElement(using: &generator)!)
            }
            let chapters = MeetingChapters.fromTopics(points, durationMilliseconds: duration)
            #expect(chapters.isEmpty || chapters.count >= 2)
            #expect(Self.isContiguous(chapters, duration: duration))
            let shortest = max(20_000, duration / 50)
            for (a, b) in zip(chapters, chapters.dropFirst()) {
                #expect(b.startMilliseconds - a.startMilliseconds >= shortest || a.source == .start)
                #expect(a.title != b.title || a.source != .topic)
            }
        }
    }

    // MARK: - The audio that is left

    @Test func shorterAudioCutsTheChaptersAtItsEnd() {
        let duration = 30 * Self.minute
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "Thermal"), Point(milliseconds: 10 * Self.minute, title: "Budget"),
                Point(milliseconds: 20 * Self.minute, title: "Hiring"),
            ], durationMilliseconds: duration)
        let cut = MeetingChapters.cut(chapters, toMilliseconds: 15 * Self.minute)
        #expect(Self.titles(cut) == ["Thermal", "Budget"])
        #expect(Self.isContiguous(cut, duration: 15 * Self.minute))
        // A chapter that would start exactly at the end is left out.
        #expect(MeetingChapters.cut(chapters, toMilliseconds: 20 * Self.minute).count == 2)
        // One chapter left is none.
        #expect(MeetingChapters.cut(chapters, toMilliseconds: 10 * Self.minute).isEmpty)
        #expect(MeetingChapters.cut(chapters, toMilliseconds: 0).isEmpty)
        // Longer audio ends the last chapter at the audio's end.
        #expect(
            MeetingChapters.cut(chapters, toMilliseconds: duration + 5_000).last?.endMilliseconds == duration + 5_000)
        #expect(MeetingChapters.cut([], toMilliseconds: duration).isEmpty)
    }

    @Test func theChapterAtATimeIsTheLastThatStarted() {
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 2 * Self.minute, title: "Thermal"),
                Point(milliseconds: 6 * Self.minute, title: "Budget"),
            ],
            durationMilliseconds: 10 * Self.minute)
        #expect(MeetingChapters.chapter(at: 0, in: chapters)?.title == "Start")
        #expect(MeetingChapters.chapter(at: 2 * Self.minute - 1, in: chapters)?.title == "Start")
        #expect(MeetingChapters.chapter(at: 2 * Self.minute, in: chapters)?.title == "Thermal")
        #expect(MeetingChapters.chapter(at: 20 * Self.minute, in: chapters)?.title == "Budget")
        #expect(MeetingChapters.chapter(at: -1, in: chapters) == nil)
        #expect(MeetingChapters.chapter(at: 0, in: []) == nil)
    }

    // MARK: - From the transcript (D9)

    /// Lines of four words, 4 s long, back to back.
    private static func talk(
        from start: Int, to end: Int, speaker: String = "me", every step: Int = 4_000,
        text: String = "we talked about it"
    ) -> [Turn] {
        stride(from: start, to: end, by: step).map {
            Turn(startMilliseconds: $0, endMilliseconds: min($0 + step, end), speaker: speaker, text: text)
        }
    }

    @Test func eightSecondsOfSilenceStartAChapterAndSevenPointNineDoNot() {
        let duration = 10 * Self.minute
        for (gap, expected) in [(8_000, 2), (7_900, 0)] {
            var turns = Self.talk(from: 0, to: 2 * Self.minute)
            turns.append(
                contentsOf: Self.talk(
                    from: 2 * Self.minute + gap, to: 9 * Self.minute, text: "next we looked at the budget today"))
            let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: duration)
            #expect(chapters.count == expected)
            if expected == 2 {
                #expect(Self.starts(chapters) == [0, 2 * Self.minute + gap])
                #expect(Self.titles(chapters) == ["we talked about it", "next we looked at the budget\u{2026}"])
                #expect(chapters.allSatisfy { $0.source == .firstWords })
                #expect(Self.isContiguous(chapters, duration: duration))
            }
        }
    }

    @Test func aPauseNeedsSixtySecondsOfChapterFirst() {
        var turns = Self.talk(from: 0, to: 50_000)
        // 8 s of silence, but the chapter has run only 58 s.
        turns.append(contentsOf: Self.talk(from: 58_000, to: 9 * Self.minute))
        #expect(MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute).isEmpty)
    }

    @Test func overlappingSidesAreNotSilence() {
        // Me stops at 2:00; the other side talks from 1:00 to 3:00 in one long line, then me again at 2:10.
        var turns = Self.talk(from: 0, to: 2 * Self.minute)
        turns.append(
            Turn(
                startMilliseconds: Self.minute, endMilliseconds: 3 * Self.minute, speaker: "others", text: "a long line"
            ))
        turns.append(contentsOf: Self.talk(from: 2 * Self.minute + 10_000, to: 9 * Self.minute))
        let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute)
        // No pause after 2:00 (the other side was speaking); a change of speaker needs 2 minutes of chapter, which
        // the turn at 1:00 does not have.
        #expect(chapters.isEmpty)
    }

    @Test func aChangeOfSpeakerAfterTheLongerRunStartsAChapter() {
        // 30 minutes: the speaker rule needs max(120 s, 150 s) = 150 s.
        let duration = 30 * Self.minute
        var turns = Self.talk(from: 0, to: 140_000, speaker: "me")
        turns.append(contentsOf: Self.talk(from: 140_000, to: 160_000, speaker: "others"))
        turns.append(contentsOf: Self.talk(from: 160_000, to: 29 * Self.minute, speaker: "me"))
        let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: duration)
        // At 140 s the chapter is too young; at 160 s it has run long enough.
        #expect(Self.starts(chapters) == [0, 160_000])
    }

    @Test func speakerKeysAreComparedAsGiven() {
        let duration = 20 * Self.minute
        var turns = Self.talk(from: 0, to: 3 * Self.minute, speaker: "Speaker 1")
        turns.append(contentsOf: Self.talk(from: 3 * Self.minute, to: 19 * Self.minute, speaker: "Speaker 2"))
        #expect(
            Self.starts(MeetingChapters.fromTranscript(turns, durationMilliseconds: duration)) == [0, 3 * Self.minute])
    }

    @Test func oneSpeakerForFortyMinutesWithNoPauseGivesNone() {
        let duration = 40 * Self.minute
        #expect(
            MeetingChapters.fromTranscript(Self.talk(from: 0, to: duration), durationMilliseconds: duration).isEmpty)
    }

    @Test func underFiveMinutesGivesNone() {
        var turns = Self.talk(from: 0, to: 2 * Self.minute)
        turns.append(contentsOf: Self.talk(from: 3 * Self.minute, to: 4 * Self.minute, speaker: "others"))
        #expect(MeetingChapters.fromTranscript(turns, durationMilliseconds: 5 * Self.minute - 1).isEmpty)
        #expect(MeetingChapters.fromTranscript(turns, durationMilliseconds: 5 * Self.minute).count == 2)
        #expect(MeetingChapters.fromTranscript([], durationMilliseconds: 60 * Self.minute).isEmpty)
    }

    @Test func titlesTakeSixWordsWithAnEllipsisOnlyWhenWordsWereLeftOut() {
        #expect(MeetingChapters.fromTranscript([], durationMilliseconds: 0).isEmpty)
        let six = Self.title(["we should ship it this week"])
        #expect(six == "we should ship it this week")
        #expect(Self.title(["we should ship it this week, Cameron"]) == "we should ship it this week,\u{2026}")
        #expect(Self.title(["  Jon, can you   hear me now?  "]) == "Jon, can you hear me now?")
    }

    @Test func aShortLineIsSkippedForTheTitleUnlessNothingLongerIsSaid() {
        #expect(Self.title(["Yeah.", "Okay so.", "Let's start with the budget."]) == "Let's start with the budget.")
        #expect(Self.title(["Yeah.", "Right."]) == "Yeah.")
    }

    @Test func textWithoutSpacesGivesItsFirstSixteenCharacters() {
        #expect(Self.title(["はい", "では来週の予定について話しましょうか。まず月曜日"]) == "では来週の予定について話しましょ\u{2026}")
        #expect(Self.title(["予定を話します"]) == "予定を話します")
        #expect(Self.title(["はい"]) == "はい")
    }

    /// The title of a two-chapter meeting's second chapter made from `lines`.
    private static func title(_ lines: [String]) -> String? {
        var turns = Self.talk(from: 0, to: 2 * Self.minute)
        for (index, line) in lines.enumerated() {
            let start = 3 * Self.minute + index * 4_000
            turns.append(Turn(startMilliseconds: start, endMilliseconds: start + 4_000, speaker: "me", text: line))
        }
        // Two-word lines after them, so only `lines` can give the title.
        turns.append(
            contentsOf: Self.talk(from: 3 * Self.minute + lines.count * 4_000, to: 9 * Self.minute, text: "uh huh"))
        let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute)
        return chapters.count == 2 ? chapters[1].title : nil
    }

    @Test func linesPastTheEndBlankLinesAndUnsortedInputAreHandled() {
        let duration = 10 * Self.minute
        var turns = Self.talk(from: 0, to: 2 * Self.minute)
        turns.append(
            Turn(
                startMilliseconds: 2 * Self.minute + 20_000, endMilliseconds: 2 * Self.minute + 24_000, speaker: "me",
                text: "\u{200B} "))
        turns.append(
            contentsOf: Self.talk(from: 3 * Self.minute, to: 9 * Self.minute, text: "then the second part began"))
        turns.append(
            Turn(
                startMilliseconds: duration + 5_000, endMilliseconds: duration + 9_000, speaker: "me",
                text: "late words here"))
        let chapters = MeetingChapters.fromTranscript(turns.reversed(), durationMilliseconds: duration)
        #expect(Self.starts(chapters) == [0, 3 * Self.minute])
        #expect(Self.titles(chapters) == ["we talked about it", "then the second part began"])
        #expect(Self.isContiguous(chapters, duration: duration))
    }

    @Test func manyRandomTranscriptsAlwaysGiveContiguousChapters() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let duration = Int.random(in: 0...(60 * Self.minute), using: &generator)
            let turns = (0..<Int.random(in: 0...200, using: &generator)).map { _ -> Turn in
                let start = Int.random(in: -5_000...(duration + 5_000), using: &generator)
                return Turn(
                    startMilliseconds: start,
                    endMilliseconds: start + Int.random(in: -1_000...30_000, using: &generator),
                    speaker: ["me", "others"].randomElement(using: &generator)!,
                    text: ["Yeah.", "we talked about it", "", "然后我们讨论预算"].randomElement(using: &generator)!)
            }
            let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: duration)
            #expect(chapters.isEmpty || chapters.count >= 2)
            #expect(Self.isContiguous(chapters, duration: duration))
            #expect(chapters.allSatisfy { !$0.title.isEmpty })
        }
    }
}
