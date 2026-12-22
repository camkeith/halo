import Foundation
import HaloCore
import Testing

@Suite struct WordTimelineTests {
    /// Words 400 ms apart, each 300 ms long.
    private static func timed(_ text: String, from start: Int = 0, step: Int = 400) -> [TranscriptWord] {
        text.split(separator: " ").enumerated().map { index, word in
            TranscriptWord(
                text: String(word), startMilliseconds: start + index * step,
                endMilliseconds: start + index * step + 300)
        }
    }

    private static func range(of word: String, in text: String) -> NSRange {
        (text as NSString).range(of: word)
    }

    @Test func exactTextAnchorsEveryWord() {
        let text = "send the report today"
        let timeline = WordTimeline(shownText: text, words: Self.timed(text), language: .en)
        #expect(timeline.entries.count == 4)
        #expect(timeline.coverage == 1)
        #expect(timeline.isUsable)
        #expect(timeline.entries.map(\.startMilliseconds) == [0, 400, 800, 1_200])
        #expect(timeline.entries.allSatisfy { $0.anchor == .literal })
        #expect(timeline.entries[2].range == Self.range(of: "report", in: text))
    }

    @Test func cleanedTextSkipsFillersAndKeepsPunctuation() {
        let spoken = Self.timed("um so we should uh send the report")
        let shown = "So we should send the report."
        let timeline = WordTimeline(shownText: shown, words: spoken, language: .en)
        #expect(timeline.entries.map(\.text) == ["So", "we", "should", "send", "the", "report"])
        #expect(timeline.coverage == 1)
        // "send" was spoken at word index 5.
        #expect(timeline.entries[3].startMilliseconds == 2_000)
        // While "uh" plays (1,600 to 1,900), "should" holds 300 ms after its end, then nothing is current.
        #expect(timeline.current(at: 1_650) == 2)
        #expect(timeline.current(at: 1_550 + 300) == nil)
        #expect(timeline.playedUpperBound(at: 1_700) == NSMaxRange(Self.range(of: "should", in: shown)))
    }

    @Test func rawTextAfterUndoAIEditLightsTheFillers() {
        let raw = "um so we should uh send the report"
        let timeline = WordTimeline(shownText: raw, words: Self.timed(raw), language: .en)
        #expect(timeline.entries.count == 8)
        #expect(timeline.entries[0].text == "um")
        #expect(timeline.coverage == 1)
    }

    @Test func dictionarySubstitutionTakesTheReplacedWordsTime() {
        let spoken = Self.timed("ask kam keith about it")
        let shown = "Ask Cam Keith about it"
        let timeline = WordTimeline(shownText: shown, words: spoken, language: .en)
        let cam = timeline.entries[1]
        #expect(cam.text == "Cam")
        #expect(cam.anchor == .none)
        #expect(cam.startMilliseconds == 400)
        #expect(timeline.coverage == 0.8)
    }

    @Test func numberRewriteSpreadsOverTheSpokenWords() {
        let spoken = Self.timed("we need twenty five chairs")
        let shown = "We need 25 chairs."
        let timeline = WordTimeline(shownText: shown, words: spoken, language: .en)
        let number = timeline.entries[2]
        #expect(number.text == "25")
        #expect(number.startMilliseconds == 800)
        #expect(number.endMilliseconds == 1_500)
        #expect(timeline.entries[3].startMilliseconds == 1_600)
    }

    @Test func snippetExpansionLightsAcrossItsTrigger() {
        let spoken = Self.timed("thanks my address")
        let shown = "Thanks 1 Infinite Loop Cupertino"
        let expansion = Self.range(of: "1 Infinite Loop Cupertino", in: shown)
        let timeline = WordTimeline(shownText: shown, words: spoken, language: .en, provenanceRanges: [expansion])
        #expect(timeline.entries.count == 5)
        #expect(timeline.entries[1...].allSatisfy { $0.anchor == .provenance })
        #expect(timeline.entries[1].startMilliseconds == 400)
        #expect(timeline.entries[4].endMilliseconds == 1_100)
        #expect(timeline.coverage == 1)
    }

    @Test func aTriggerOnlyDictationKeepsFullCoverage() {
        let spoken = Self.timed("my address")
        let shown = "1 Infinite Loop, Cupertino, CA 95014"
        let timeline = WordTimeline(
            shownText: shown, words: spoken, language: .en,
            provenanceRanges: [NSRange(location: 0, length: (shown as NSString).length)])
        #expect(timeline.coverage == 1)
        #expect(timeline.isUsable)
    }

    @Test func fiveWordsAndATwelveWordExpansionKeepHighlighting() {
        let spoken = Self.timed("please send it to sig")
        let expansion = "Best regards and many thanks for all your help this week from Cam"
        let shown = "Please send it to " + expansion
        let timeline = WordTimeline(
            shownText: shown, words: spoken, language: .en, provenanceRanges: [Self.range(of: expansion, in: shown)])
        #expect(timeline.isUsable)
        #expect(timeline.coverage == 1)
    }

    @Test func anEditedExpansionFallsBackToLiteralCoverage() {
        let spoken = Self.timed("please send it to sig")
        let shown = "Please send it to Best regards and many thanks for all your help this week from Cam"
        let timeline = WordTimeline(shownText: shown, words: spoken, language: .en)
        #expect(timeline.coverage == 4.0 / 17.0)
        #expect(!timeline.isUsable)
    }

    @Test func aProvenanceRangeWithNothingHeardDoesNotCount() {
        let spoken = Self.timed("hello there")
        let shown = "hello extra there"
        let timeline = WordTimeline(
            shownText: shown, words: spoken, language: .en, provenanceRanges: [Self.range(of: "extra", in: shown)])
        #expect(timeline.entries[1].anchor == .none)
        // It shares the silence between the anchors.
        #expect(timeline.entries[1].startMilliseconds == 300)
        #expect(timeline.entries[1].endMilliseconds == 400)
    }

    @Test func correctedTextRealignsAroundTheEdit() {
        let spoken = Self.timed("the meeting is on tuesday at noon")
        let shown = "The meeting is on Wednesday at noon."
        let timeline = WordTimeline(shownText: shown, words: spoken, language: .en)
        #expect(timeline.entries[4].text == "Wednesday")
        #expect(timeline.entries[4].startMilliseconds == 1_600)
        #expect(abs(timeline.coverage - 6.0 / 7.0) < 0.0001)
    }

    @Test func underHalfCoverageIsUnusable() {
        let timeline = WordTimeline(
            shownText: "completely different words here now", words: Self.timed("nothing in common at all"),
            language: .en)
        #expect(!timeline.isUsable)
        #expect(WordTimeline(shownText: "", words: Self.timed("a b"), language: .en).isUsable == false)
    }

    @Test func startsNeverDecreaseOnShuffledInput() {
        var words = Self.timed("one two three four five six seven")
        words.swapAt(1, 5)
        words.swapAt(0, 3)
        let timeline = WordTimeline(shownText: "one two three four five six seven", words: words, language: .en)
        for (a, b) in zip(timeline.entries, timeline.entries.dropFirst()) {
            #expect(a.startMilliseconds <= b.startMilliseconds)
        }
        for entry in timeline.entries { #expect(entry.endMilliseconds >= entry.startMilliseconds) }
    }

    @Test func foldingIgnoresCaseDiacriticsWidthAndApostrophes() {
        let spoken = [
            TranscriptWord(text: "cafe", startMilliseconds: 0, endMilliseconds: 200),
            TranscriptWord(text: "don't", startMilliseconds: 300, endMilliseconds: 500),
            TranscriptWord(text: "ＡＢＣ", startMilliseconds: 600, endMilliseconds: 800),
        ]
        let timeline = WordTimeline(shownText: "Café don\u{2019}t ABC", words: spoken, language: .en)
        #expect(timeline.coverage == 1)
    }

    @Test func japaneseIsTokenizedWithTheLanguage() {
        let shown = "今日は良い天気です"
        let spoken = [
            TranscriptWord(text: "今日", startMilliseconds: 0, endMilliseconds: 300),
            TranscriptWord(text: "は", startMilliseconds: 300, endMilliseconds: 400),
            TranscriptWord(text: "良い", startMilliseconds: 400, endMilliseconds: 700),
            TranscriptWord(text: "天気", startMilliseconds: 700, endMilliseconds: 1_000),
            TranscriptWord(text: "です", startMilliseconds: 1_000, endMilliseconds: 1_300),
        ]
        let timeline = WordTimeline(shownText: shown, words: spoken, language: .ja)
        #expect(timeline.entries.count > 1)
        #expect(timeline.isUsable)
    }

    @Test func currentWordInsideAGapAndAPause() {
        let words = [
            TranscriptWord(text: "first", startMilliseconds: 0, endMilliseconds: 400),
            TranscriptWord(text: "second", startMilliseconds: 600, endMilliseconds: 900),
            TranscriptWord(text: "third", startMilliseconds: 2_900, endMilliseconds: 3_200),
        ]
        let timeline = WordTimeline(shownText: "first second third", words: words, language: .en)
        #expect(timeline.current(at: 200) == 0)
        #expect(timeline.current(at: 500) == 0)  // a 200 ms gap holds
        #expect(timeline.current(at: 1_500) == nil)  // a 2 s pause clears it
        #expect(timeline.current(at: 3_000) == 2)
        #expect(timeline.index(at: -10) == nil)
        #expect(timeline.playedUpperBound(at: -10) == 0)
        #expect(timeline.words(near: 1_500, limit: 6) == ["third"])
        #expect(timeline.words(near: 100, limit: 2) == ["first", "second"])
        #expect(timeline.entry(containing: 8) == 1)
    }

    @Test func steppingByWordNeverSticks() {
        let words = [
            TranscriptWord(text: "first", startMilliseconds: 1_001, endMilliseconds: 1_400),
            TranscriptWord(text: "second", startMilliseconds: 1_600, endMilliseconds: 1_900),
            TranscriptWord(text: "third", startMilliseconds: 2_900, endMilliseconds: 3_200),
        ]
        let timeline = WordTimeline(shownText: "first second third", words: words, language: .en)
        #expect(timeline.start(after: 0) == 1_001)
        #expect(timeline.start(after: 1_001) == 1_600)
        #expect(timeline.start(after: 2_000) == 2_900)
        #expect(timeline.start(after: 2_900) == nil)
        // From inside a word and from its own start alike, back is the word before it.
        #expect(timeline.start(before: 3_000) == 1_600)
        #expect(timeline.start(before: 1_600) == 1_001)
        #expect(timeline.start(before: 1_200) == 1_001)
        #expect(timeline.start(before: 500) == nil)
    }

    @Test func twoThousandTokensAlignQuickly() {
        let vocabulary = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet"]
        let spoken = (0..<2_000).map { index in
            TranscriptWord(
                text: vocabulary[index % 10] + "\(index / 10)", startMilliseconds: index * 300,
                endMilliseconds: index * 300 + 250)
        }
        let shownWords = spoken.enumerated().map { index, word in index % 10 == 3 ? "edited\(index)" : word.text }
        let shown = shownWords.joined(separator: " ")
        _ = WordTimeline(shownText: "warm up", words: Self.timed("warm up"), language: .en)
        // This thread's own processor time, the best of three: suites running beside it stretch the wall clock, not
        // the work, and the work is what this bounds.
        let work = (0..<3).map { _ in
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let timeline = WordTimeline(shownText: shown, words: spoken, language: .en)
            let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            #expect(timeline.isUsable)
            return Duration.nanoseconds(Int64(end - start))
        }.min()!
        #expect(work < timingBudget(.milliseconds(20)))
    }
}
