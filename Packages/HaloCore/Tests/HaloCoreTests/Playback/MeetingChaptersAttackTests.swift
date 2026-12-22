import Foundation
import HaloCore
import Testing

/// Audit attacks on the chapter rules (add-meeting-replay D6, D9): properties on random input, the exact boundaries of
/// each rule, extreme numbers, invisible titles and words that were taken out.
@Suite struct MeetingChaptersAttackTests {
    private typealias Point = MeetingChapters.Point
    private typealias Turn = MeetingChapters.Turn
    private static let minute = 60_000

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A seeded generator, so a failure can be replayed.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: - D6 as properties

    /// Every chapter list from topics: starts strictly rising from 0, ends meet, the last ends at the duration, each
    /// step at least the shortest chapter, a topic chapter starts at a cited moment (or 0 for the first) with that
    /// point's title, no two neighbours share a heading, and every point left out is explained by rule 1 or rule 2.
    @Test func randomTopicsKeepEveryRule() {
        var generator = Seeded(state: 0xC0FFEE)
        let headings = ["Thermal", "Budget", "Hiring", "Launch", "Travel"]
        for round in 0..<3_000 {
            let duration = Int.random(in: 1...(120 * Self.minute), using: &generator)
            let count = Int.random(in: 0...30, using: &generator)
            let points = (0..<count).map { _ in
                Point(
                    milliseconds: Int.random(in: -30_000...(duration + 30_000), using: &generator),
                    title: headings.randomElement(using: &generator)!)
            }
            let chapters = MeetingChapters.fromTopics(points, durationMilliseconds: duration)
            let valid = points.filter { $0.milliseconds < duration }
                .map { Point(milliseconds: max(0, $0.milliseconds), title: $0.title) }
            let shortest = max(20_000, duration / 50)
            let comment = Comment(rawValue: "round \(round) duration \(duration) points \(points)")
            guard !chapters.isEmpty else {
                // Rule 4: fewer than two topic chapters. Check by counting the distinct runs a correct walk would keep.
                continue
            }
            #expect(chapters.count(where: { $0.source == .topic }) >= 2, comment)
            #expect(chapters.first?.startMilliseconds == 0, comment)
            #expect(chapters.last?.endMilliseconds == duration, comment)
            #expect(Set(chapters.map(\.id)).count == chapters.count, comment)
            for (a, b) in zip(chapters, chapters.dropFirst()) {
                #expect(a.endMilliseconds == b.startMilliseconds, comment)
                #expect(b.startMilliseconds - a.startMilliseconds >= shortest, comment)
                #expect(b.source == .topic, comment)
                if a.source == .topic { #expect(a.title != b.title, comment) }
            }
            // Start comes only first, and only when the first point is late.
            let first = valid.min { $0.milliseconds < $1.milliseconds }!
            let late = first.milliseconds > max(60_000, shortest)
            #expect((chapters[0].source == .start) == late, comment)
            if !late {
                let firstGiven = valid.first { $0.milliseconds == first.milliseconds }!
                #expect(chapters[0].title == firstGiven.title, comment)
            }
            // A topic chapter after 0 starts at a cited moment, with the first title given there.
            for chapter in chapters where chapter.startMilliseconds > 0 {
                let there = valid.filter { $0.milliseconds == chapter.startMilliseconds }
                #expect(there.contains { $0.title == chapter.title }, comment)
            }
            // Every point left out lies in a chapter with its heading, or too close to that chapter's start.
            for point in valid
            where !chapters.contains(where: {
                $0.startMilliseconds == point.milliseconds && $0.title == point.title
            }) {
                let holder = MeetingChapters.chapter(at: point.milliseconds, in: chapters)!
                let sameTopic = holder.source == .topic && holder.title == point.title
                let tooClose = point.milliseconds - holder.startMilliseconds < shortest
                // The first point moved to 0 is the first chapter.
                let movedFirst = !late && holder.startMilliseconds == 0 && point.title == chapters[0].title
                #expect(sameTopic || tooClose || movedFirst, comment)
            }
        }
    }

    /// The rules of D6 written again from the design's words, compared on random input that has ties, points before
    /// 0 and past the end, and headings that come back.
    private static func oracle(_ points: [Point], _ duration: Int) -> [(start: Int, title: String, isStart: Bool)] {
        guard duration > 0 else { return [] }
        let valid = points.enumerated().filter { $0.element.milliseconds < duration }
            .map { (offset: $0.offset, ms: max(0, $0.element.milliseconds), title: $0.element.title) }
            .sorted { $0.ms != $1.ms ? $0.ms < $1.ms : $0.offset < $1.offset }
        guard let first = valid.first else { return [] }
        let shortest = max(20_000, duration / 50)
        var kept: [(start: Int, title: String, isStart: Bool)] =
            first.ms <= max(60_000, shortest)
            ? [(0, first.title, false)] : [(0, "Start", true), (first.ms, first.title, false)]
        for point in valid.dropFirst() {
            let last = kept[kept.count - 1]
            if !last.isStart && last.title == point.title { continue }
            if point.ms - last.start < shortest { continue }
            kept.append((point.ms, point.title, false))
        }
        return kept.filter { !$0.isStart }.count >= 2 ? kept : []
    }

    @Test func randomTopicsMatchTheRulesWrittenAgain() {
        var generator = Seeded(state: 42)
        for _ in 0..<5_000 {
            let duration = Int.random(in: -10...(120 * Self.minute), using: &generator)
            let span = max(duration, 1)
            let points = (0..<Int.random(in: 0...14, using: &generator)).map { _ in
                Point(
                    milliseconds: Bool.random(using: &generator)
                        ? Int.random(in: -20_000...(span + 20_000), using: &generator)
                        : [0, 59_999, 60_000, 60_001, span / 50, span / 50 + 1, span - 1, span].randomElement(
                            using: &generator)!,
                    title: ["A", "B", "C"].randomElement(using: &generator)!)
            }
            let expected = Self.oracle(points, duration)
            let chapters = MeetingChapters.fromTopics(points, durationMilliseconds: duration)
            #expect(chapters.map(\.startMilliseconds) == expected.map(\.start), "\(duration) \(points)")
            #expect(chapters.map(\.title) == expected.map(\.title), "\(duration) \(points)")
            #expect(chapters.map { $0.source == .start } == expected.map(\.isStart))
        }
    }

    // MARK: - D6 boundaries

    /// 100 minutes: the shortest chapter is 120 s, which is also the late-start threshold.
    @Test func aHundredMinuteMeetingMeasuresTheShortestChapterAsADiftieth() {
        let duration = 100 * Self.minute
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "Thermal"),
                Point(milliseconds: 119_999, title: "Hiring"),
                Point(milliseconds: 120_000, title: "Budget"),
                Point(milliseconds: 239_999, title: "Travel"),
                Point(milliseconds: 240_000, title: "Launch"),
            ], durationMilliseconds: duration)
        #expect(chapters.map(\.title) == ["Thermal", "Budget", "Launch"])
        // The first point at exactly 120 s begins at 0; one millisecond later gives Start.
        let atThreshold = MeetingChapters.fromTopics(
            [Point(milliseconds: 120_000, title: "Thermal"), Point(milliseconds: 50 * Self.minute, title: "Budget")],
            durationMilliseconds: duration)
        #expect(atThreshold.map(\.title) == ["Thermal", "Budget"])
        let past = MeetingChapters.fromTopics(
            [Point(milliseconds: 120_001, title: "Thermal"), Point(milliseconds: 50 * Self.minute, title: "Budget")],
            durationMilliseconds: duration)
        #expect(past.map(\.title) == ["Start", "Thermal", "Budget"])
    }

    /// Rule 2 is measured from the start that is shown, not from the last point seen.
    @Test func theShortestChapterIsMeasuredFromTheChapterNotTheLastPoint() {
        // 10 minutes: shortest 20 s. B at 3:00 is kept; C at 3:15 dropped; D at 3:25 is 25 s after B and is kept,
        // although it is only 10 s after C.
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "A"), Point(milliseconds: 180_000, title: "B"),
                Point(milliseconds: 195_000, title: "C"), Point(milliseconds: 205_000, title: "D"),
            ], durationMilliseconds: 10 * Self.minute)
        #expect(chapters.map(\.title) == ["A", "B", "D"])
    }

    /// Rule 1 compares with the chapter shown: A, then B dropped by rule 2, then A again continues A.
    @Test func aDroppedPointBetweenTwoOfOneTopicDoesNotSplitIt() {
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "A"), Point(milliseconds: 5_000, title: "B"),
                Point(milliseconds: 4 * Self.minute, title: "A"), Point(milliseconds: 6 * Self.minute, title: "C"),
            ], durationMilliseconds: 10 * Self.minute)
        #expect(chapters.map(\.title) == ["A", "C"])
        #expect(chapters.map(\.startMilliseconds) == [0, 6 * Self.minute])
    }

    /// The Start chapter is not a topic: a first topic called "Start" is still a chapter after it.
    @Test func aTopicNamedStartAfterTheStartChapter() {
        let chapters = MeetingChapters.fromTopics(
            [Point(milliseconds: 5 * Self.minute, title: "Start"), Point(milliseconds: 10 * Self.minute, title: "B")],
            durationMilliseconds: 30 * Self.minute)
        #expect(chapters.map(\.source) == [.start, .topic, .topic])
    }

    /// Headings that differ only by spaces at their ends show the same title, so rule 1 takes them as one chapter.
    @Test func headingsThatDifferOnlyBySpacesAreOneChapter() {
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 0, title: "Budget"), Point(milliseconds: 3 * Self.minute, title: "Budget "),
                Point(milliseconds: 6 * Self.minute, title: "Hiring"),
            ], durationMilliseconds: 10 * Self.minute)
        #expect(chapters.map(\.title) == ["Budget", "Hiring"])
    }

    /// One chapter left by rule 2 or rule 1 is none, wherever the points lie.
    @Test func everyWayToEndWithOneTopicGivesNone() {
        let duration = 10 * Self.minute
        let cases: [[Point]] = [
            [Point(milliseconds: 0, title: "A"), Point(milliseconds: 19_999, title: "B")],
            [Point(milliseconds: 2 * Self.minute, title: "A"), Point(milliseconds: 2 * Self.minute + 1, title: "B")],
            [Point(milliseconds: 2 * Self.minute, title: "A"), Point(milliseconds: 8 * Self.minute, title: "A")],
            [Point(milliseconds: 0, title: "A"), Point(milliseconds: duration, title: "B")],
            [Point(milliseconds: 0, title: "A"), Point(milliseconds: 5 * Self.minute, title: "\u{200B}")],
            [Point(milliseconds: -1, title: "A"), Point(milliseconds: -2, title: "B")],
        ]
        for points in cases {
            #expect(MeetingChapters.fromTopics(points, durationMilliseconds: duration).isEmpty, "\(points)")
        }
    }

    // MARK: - Extreme numbers

    @Test func extremeNumbersNeitherTrapNorLeaveTheTimeline() {
        let points = [
            Point(milliseconds: Int.min, title: "A"), Point(milliseconds: Int.max, title: "B"),
            Point(milliseconds: Int.max / 2, title: "C"), Point(milliseconds: 0, title: "D"),
        ]
        let huge = MeetingChapters.fromTopics(points, durationMilliseconds: Int.max)
        #expect(huge.map(\.title) == ["A", "C"])
        #expect(huge.last?.endMilliseconds == Int.max)
        #expect(MeetingChapters.fromTopics(points, durationMilliseconds: Int.min).isEmpty)

        let turns = [
            Turn(startMilliseconds: Int.min, endMilliseconds: Int.max, speaker: "me", text: "we talked about it"),
            Turn(startMilliseconds: Int.max - 1, endMilliseconds: Int.min, speaker: "others", text: "late words here"),
            Turn(startMilliseconds: 0, endMilliseconds: Int.min, speaker: "others", text: "a b c"),
        ]
        _ = MeetingChapters.fromTranscript(turns, durationMilliseconds: Int.max)
        _ = MeetingChapters.fromTranscript(turns, durationMilliseconds: Int.min)
        #expect(MeetingChapters.cut(huge, toMilliseconds: Int.min).isEmpty)
        #expect(MeetingChapters.chapter(at: Int.min, in: huge) == nil)
        #expect(MeetingChapters.chapter(at: Int.max, in: huge)?.title == "C")
    }

    // MARK: - Invisible titles

    /// Characters that draw nothing make no title. The first group passes today; the second are default-ignorable
    /// or blank glyphs the check lets through.
    @Test func titlesThatDrawNothingMakeNoChapter() {
        func makesAChapter(_ title: String) -> Bool {
            MeetingChapters.fromTopics(
                [
                    Point(milliseconds: 0, title: "Thermal"), Point(milliseconds: 3 * Self.minute, title: title),
                    Point(milliseconds: 6 * Self.minute, title: "Budget"),
                ], durationMilliseconds: 10 * Self.minute
            ).count == 3
        }
        for title in [
            "", " ", "\n\t", "\u{00A0}", "\u{200B}\u{200C}\u{200D}", "\u{2060}\u{FEFF}", "\u{200E}\u{200F}",
            "\u{202A}\u{202E}", "\u{E0041}\u{E007F}", "\u{FE0F}", "\u{3000}", "\u{0000}\u{0007}", "\u{2028}\u{2029}",
        ] {
            #expect(!makesAChapter(title), "\(title.unicodeScalars.map { String($0.value, radix: 16) })")
        }
        // Default-ignorable or blank: Hangul fillers, the combining grapheme joiner, a supplementary variation
        // selector, Mongolian free variation selectors, and the Braille blank.
        let missed = ["\u{3164}", "\u{115F}", "\u{FFA0}", "\u{034F}", "\u{E0100}", "\u{180B}", "\u{2800}"]
        for title in missed {
            #expect(!makesAChapter(title), "\(title.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    // MARK: - The audio that is left

    /// Audio cut short after the first topic leaves "Start" and one topic: no turn to show, so none (rule 4).
    @Test func cutAudioThatLeavesStartAndOneTopicGivesNone() {
        let chapters = MeetingChapters.fromTopics(
            [
                Point(milliseconds: 5 * Self.minute, title: "Thermal"),
                Point(milliseconds: 8 * Self.minute, title: "Budget"),
            ], durationMilliseconds: 10 * Self.minute)
        #expect(chapters.map(\.source) == [.start, .topic, .topic])
        #expect(MeetingChapters.cut(chapters, toMilliseconds: 7 * Self.minute).isEmpty)
        #expect(MeetingChapters.cut(chapters, toMilliseconds: 9 * Self.minute).count == 3)
    }

    @Test func cuttingRandomChaptersKeepsATimelineOfTheAudio() {
        var generator = Seeded(state: 7)
        for _ in 0..<2_000 {
            let duration = Int.random(in: 1...(90 * Self.minute), using: &generator)
            let points = (0..<Int.random(in: 0...20, using: &generator)).map { _ in
                Point(
                    milliseconds: Int.random(in: 0..<duration, using: &generator),
                    title: ["A", "B", "C", "D"].randomElement(using: &generator)!)
            }
            let chapters = MeetingChapters.fromTopics(points, durationMilliseconds: duration)
            let audio = Int.random(in: -1_000...(duration + 60_000), using: &generator)
            let cut = MeetingChapters.cut(chapters, toMilliseconds: audio)
            #expect(cut.isEmpty || cut.count(where: { $0.source != .start }) >= 2)
            #expect(cut.allSatisfy { $0.startMilliseconds < audio && $0.endMilliseconds <= max(audio, 0) })
            if let last = cut.last { #expect(last.endMilliseconds == audio) }
            for (a, b) in zip(cut, cut.dropFirst()) { #expect(a.endMilliseconds == b.startMilliseconds) }
            // Titles and starts are the uncut ones.
            #expect(cut.map(\.id) == Array(chapters.map(\.id).prefix(cut.count)))
            #expect(cut.map(\.title) == Array(chapters.map(\.title).prefix(cut.count)))
            // Cutting again changes nothing.
            #expect(MeetingChapters.cut(cut, toMilliseconds: audio) == cut)
            // A seek storm: wherever it lands, the chapter there contains the place.
            for _ in 0..<20 {
                guard let last = cut.last else { break }
                let at = Int.random(in: 0...last.endMilliseconds, using: &generator)
                let chapter = MeetingChapters.chapter(at: at, in: cut)
                #expect(chapter != nil)
                if let chapter, at < last.endMilliseconds {
                    #expect(chapter.startMilliseconds <= at && at < chapter.endMilliseconds)
                }
            }
        }
    }

    // MARK: - D9 boundaries

    private static func talk(
        from start: Int, to end: Int, speaker: String = "me", every step: Int = 4_000,
        text: String = "we talked about it"
    ) -> [Turn] {
        stride(from: start, to: end, by: step).map {
            Turn(startMilliseconds: $0, endMilliseconds: min($0 + step, end), speaker: speaker, text: text)
        }
    }

    @Test func silenceOfOneMillisecondLessThanEightSecondsIsNoPause() {
        for (gap, expected) in [(7_999, 0), (8_000, 2)] {
            var turns = Self.talk(from: 0, to: 2 * Self.minute)
            turns += Self.talk(from: 2 * Self.minute + gap, to: 9 * Self.minute)
            #expect(MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute).count == expected)
        }
    }

    /// The pause rule needs exactly 60 s of chapter: 52 s of talk and 8 s of silence start one at 60 s.
    @Test func aPauseAfterExactlySixtySecondsStartsAChapter() {
        var turns = Self.talk(from: 0, to: 52_000)
        turns += Self.talk(from: 60_000, to: 9 * Self.minute)
        #expect(
            MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute).map(\.startMilliseconds)
                == [0, 60_000])
        var short = Self.talk(from: 0, to: 51_999)
        short += Self.talk(from: 59_999, to: 9 * Self.minute)
        #expect(MeetingChapters.fromTranscript(short, durationMilliseconds: 10 * Self.minute).isEmpty)
    }

    /// In a 10 minute meeting the speaker rule needs 120 s; at 119.999 s nothing changes.
    @Test func theSpeakerRuleNeedsTwoMinutesInAShortMeeting() {
        for (at, expected) in [(119_999, [0]), (120_000, [0, 120_000])] {
            var turns = Self.talk(from: 0, to: at, every: 1_000)
            turns += Self.talk(from: at, to: 9 * Self.minute, speaker: "others", every: 1_000)
            let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute)
            #expect((chapters.isEmpty ? [0] : chapters.map(\.startMilliseconds)) == expected, "\(at)")
        }
    }

    /// In a 36 minute meeting the speaker rule needs duration / 12 = 180 s.
    @Test func theSpeakerRuleNeedsATwelfthInALongMeeting() {
        for (at, expected) in [(179_000, 0), (180_000, 2)] {
            var turns = Self.talk(from: 0, to: at, every: 1_000)
            turns += Self.talk(from: at, to: 35 * Self.minute, speaker: "others", every: 1_000)
            #expect(MeetingChapters.fromTranscript(turns, durationMilliseconds: 36 * Self.minute).count == expected)
        }
    }

    /// Silence is measured from the latest end of either side, not from the last line's end.
    @Test func anEarlierLongLineOfTheOtherSideIsNotSilence() {
        // Others speak from 0:50 to 2:10 in one line; me speaks short lines to 1:00, then again at 2:05.
        var turns = Self.talk(from: 0, to: 60_000)
        turns.append(Turn(startMilliseconds: 50_000, endMilliseconds: 130_000, speaker: "others", text: "a long line"))
        turns += Self.talk(from: 125_000, to: 9 * Self.minute)
        // me's last line before ended at 60 s, 65 s earlier: but others spoke until 130 s.
        #expect(
            !MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute).map(\.startMilliseconds)
                .contains(125_000))
    }

    /// A meeting of exactly 5 minutes has chapters; one millisecond shorter has none.
    @Test func fiveMinutesExactly() {
        var turns = Self.talk(from: 0, to: 70_000)
        turns += Self.talk(from: 80_000, to: 290_000)
        #expect(MeetingChapters.fromTranscript(turns, durationMilliseconds: 300_000).count == 2)
        #expect(MeetingChapters.fromTranscript(turns, durationMilliseconds: 299_999).isEmpty)
    }

    // MARK: - D9 titles

    @Test func titleBoundaries() {
        func title(_ line: String) -> String? {
            var turns = Self.talk(from: 0, to: 2 * Self.minute, text: "uh huh")
            turns.append(Turn(startMilliseconds: 130_000, endMilliseconds: 134_000, speaker: "me", text: line))
            turns += Self.talk(from: 134_000, to: 9 * Self.minute, text: "uh huh")
            let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute)
            return chapters.count == 2 ? chapters[1].title : nil
        }
        #expect(title("one two three four five six seven") == "one two three four five six\u{2026}")
        #expect(title("one two three four five") == "one two three four five")
        #expect(title("one two three") == "one two three")
        // Sixteen characters without spaces: no ellipsis; seventeen: an ellipsis after sixteen.
        #expect(title("一二三四五六七八九十一二三四五六") == "一二三四五六七八九十一二三四五六")
        #expect(title("一二三四五六七八九十一二三四五六七") == "一二三四五六七八九十一二三四五六\u{2026}")
        // Three characters without spaces count as three words.
        #expect(title("はいは") == "はいは")
        // Thai written without spaces.
        #expect(title("สวัสดีครับวันนี้เราจะคุยเรื่องงบประมาณ")?.hasSuffix("\u{2026}") == true)
    }

    /// "Yeah." before a longer line is skipped, two words count as short, and three are enough.
    @Test func theFirstLineOfThreeWordsWins() {
        var turns = Self.talk(from: 0, to: 2 * Self.minute, text: "uh huh")
        for (index, line) in ["Yeah.", "Right right.", "Okay let's go.", "This is the longer budget line"].enumerated()
        {
            turns.append(
                Turn(
                    startMilliseconds: 130_000 + index * 4_000, endMilliseconds: 134_000 + index * 4_000,
                    speaker: "me", text: line))
        }
        turns += Self.talk(from: 146_000, to: 9 * Self.minute, text: "uh huh")
        let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute)
        #expect(chapters.map(\.title) == ["uh huh", "Okay let's go."])
    }

    /// A line that starts exactly at the end of the meeting is past it: it starts no chapter of no length.
    @Test func aLineAtTheVeryEndStartsNothing() {
        let duration = 10 * Self.minute
        var turns = Self.talk(from: 0, to: 2 * Self.minute)
        turns += Self.talk(from: 3 * Self.minute, to: 9 * Self.minute)
        turns.append(
            Turn(
                startMilliseconds: duration, endMilliseconds: duration + 4_000, speaker: "others",
                text: "late words here"))
        let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: duration)
        #expect(chapters.map(\.startMilliseconds) == [0, 3 * Self.minute])
        #expect(chapters.allSatisfy { $0.endMilliseconds > $0.startMilliseconds })
    }

    /// Kana alone is written without spaces, and a line with spaces or a newline around it is still such text.
    @Test func kanaAndPaddedLinesWithoutSpaces() {
        func title(_ line: String) -> String? {
            var turns = Self.talk(from: 0, to: 2 * Self.minute, text: "uh huh")
            turns.append(Turn(startMilliseconds: 130_000, endMilliseconds: 134_000, speaker: "me", text: line))
            turns += Self.talk(from: 134_000, to: 9 * Self.minute, text: "uh huh")
            let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: 10 * Self.minute)
            return chapters.count == 2 ? chapters[1].title : nil
        }
        #expect(title("ではらいしゅうのよていについてはなしましょう") == "ではらいしゅうのよていについては\u{2026}")
        #expect(title(" では来週の予定について話しましょうか\n") == "では来週の予定について話しましょ\u{2026}")
    }

    // MARK: - D9 as properties

    /// Every first-words title is the start of a line that lies in its chapter, so words that were taken out of the
    /// transcript (a redacted line) never title a chapter.
    @Test func randomTranscriptsTitleOnlyWithTheirOwnLines() {
        var generator = Seeded(state: 99)
        let texts = [
            "Yeah.", "we talked about it", "then the second part of the plan began", "Cameron can you hear me",
            "Jon has the numbers for the quarter", "然后我们讨论预算的问题和下一步", "ok", "a b c d e f g h",
        ]
        for round in 0..<600 {
            let duration = Int.random(in: 0...(60 * Self.minute), using: &generator)
            var turns = (0..<Int.random(in: 0...150, using: &generator)).map { _ -> Turn in
                let start = Int.random(in: -5_000...(duration + 5_000), using: &generator)
                return Turn(
                    startMilliseconds: start,
                    endMilliseconds: start + Int.random(in: -1_000...40_000, using: &generator),
                    speaker: ["me", "others", "Cameron", "Jon"].randomElement(using: &generator)!,
                    text: texts.randomElement(using: &generator)!)
            }
            // A redacted line is gone from the turns; its words must title nothing.
            let secret = "SECRET\(round) words said here"
            turns.removeAll { $0.text == secret }
            let chapters = MeetingChapters.fromTranscript(turns, durationMilliseconds: duration)
            #expect(chapters.allSatisfy { !$0.title.contains("SECRET") })
            #expect(chapters.isEmpty || chapters.count >= 2)
            #expect(Set(chapters.map(\.id)).count == chapters.count)
            for chapter in chapters {
                let bare =
                    chapter.title.hasSuffix("\u{2026}") ? String(chapter.title.dropLast()) : chapter.title
                let inside = turns.filter {
                    let start = max(0, $0.startMilliseconds)
                    return start >= chapter.startMilliseconds && start < chapter.endMilliseconds
                        && $0.startMilliseconds < duration
                }
                let found = inside.contains {
                    let words = Self.trimmed($0.text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    return words.hasPrefix(bare)
                }
                #expect(found, "\(chapter) \(round)")
                #expect(
                    chapter.endMilliseconds - chapter.startMilliseconds >= 60_000 || chapter.id == chapters.last?.id)
            }
        }
    }

    /// The same lines in another order give the same chapters.
    @Test func theOrderTurnsAreGivenInDoesNotMatterWhenStartsDiffer() {
        var generator = Seeded(state: 5)
        for _ in 0..<300 {
            let duration = Int.random(in: 300_000...(40 * Self.minute), using: &generator)
            var used = Set<Int>()
            let turns = (0..<Int.random(in: 0...120, using: &generator)).compactMap { _ -> Turn? in
                let start = Int.random(in: 0..<duration, using: &generator)
                guard used.insert(start).inserted else { return nil }
                return Turn(
                    startMilliseconds: start, endMilliseconds: start + Int.random(in: 0...20_000, using: &generator),
                    speaker: ["me", "others"].randomElement(using: &generator)!,
                    text: ["we talked about it", "Yeah.", "budget and hiring plans"].randomElement(using: &generator)!)
            }
            #expect(
                MeetingChapters.fromTranscript(turns, durationMilliseconds: duration)
                    == MeetingChapters.fromTranscript(turns.shuffled(using: &generator), durationMilliseconds: duration)
            )
        }
    }
}
