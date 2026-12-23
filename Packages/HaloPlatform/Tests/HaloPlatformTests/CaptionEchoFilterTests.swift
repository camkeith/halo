import HaloCore
import Testing

@testable import HaloPlatform

/// Which of Me's words the live captions card shows while the call plays through the speakers (add-notch-meetings D13).
@Suite struct CaptionEchoFilterTests {
    private static func segment(_ start: Int, _ end: Int, _ text: String) -> LiveTranscriptSegment {
        LiveTranscriptSegment(startMilliseconds: start, endMilliseconds: end, text: text)
    }

    /// One track as the live engine transcribes it (`MeetingSession`): 11 s blocks from the track's own first second,
    /// each once 2 s more were heard.
    private struct Track {
        /// The second the track opened at.
        let base: Int
        let lines: [LiveTranscriptSegment]

        /// The meeting's time up to which the track is transcribed after `second`.
        func transcribed(at second: Int) -> Int {
            second - base < 13 ? base * 1_000 : (base + (second - base - 13) / 11 * 11 + 11) * 1_000
        }

        /// The lines the update of `second` confirms.
        func confirmed(at second: Int) -> [LiveTranscriptSegment] {
            let block = transcribed(at: second - 1)..<transcribed(at: second)
            return lines.filter { block.contains($0.startMilliseconds) }
        }
    }

    /// What the card shows as Me over a call on speakers, fed once a second as `MeetingCoordinator` does.
    private static func shown(me: Track, call: Track, seconds: Int = 120) -> [(text: String, second: Int)] {
        var bleed = BleedDetector(route: .speakers)
        var filter = CaptionEchoFilter()
        filter.callMissing(0..<call.base * 1_000)
        var shown: [(text: String, second: Int)] = []
        for second in 1...seconds {
            // Me's update first, the order in which an echo can come before the words it repeats.
            for line in me.confirmed(at: second) where !bleed.addMe(line).bleed { filter.add(line, onSpeakers: true) }
            shown += filter.take(checkedBy: bleed, callRecording: second > call.base).map { ($0.text, second) }
            guard second > call.base else { continue }
            for line in call.confirmed(at: second) { bleed.addOthers(line) }
            filter.callTranscribed(call.base * 1_000..<call.transcribed(at: second))
        }
        return shown
    }

    /// One sentence every 3 s, each with its own words.
    private static func talk(words: Int, seconds: Int = 120) -> [LiveTranscriptSegment] {
        (0..<seconds / 3).map { index in
            segment(
                index * 3_000, index * 3_000 + 2_800, (0..<words).map { "word\(index)x\($0)" }.joined(separator: " "))
        }
    }

    /// The call never shows as the person's own, however far apart the two tracks opened (Meeting audio allowed or
    /// In person turned off during the call) and however short its sentences are.
    @Test(arguments: 0...23, [1, 2, 4, 8]) func theCallNeverShowsAsMe(apart: Int, words: Int) {
        let call = Self.talk(words: words)
        let echo = call.map { Self.segment($0.startMilliseconds + 60, $0.endMilliseconds + 60, $0.text) }
        let shown = Self.shown(me: Track(base: 0, lines: echo), call: Track(base: apart, lines: call))
        #expect(shown.isEmpty, "\(shown.count) lines, tracks \(apart) s apart")
    }

    /// The person's own words do show: every sentence once, in order, and as soon as both tracks are transcribed that
    /// far (a block of 11 s, its 2 s of context and the next update).
    @Test(arguments: [0, 4, 9]) func myOwnWordsShowOnce(apart: Int) {
        let mine = (0..<9).map {
            Self.segment(12_000 + $0 * 10_000, 13_500 + $0 * 10_000, "I will send plan number \($0) to Jon")
        }
        let shown = Self.shown(
            me: Track(base: 0, lines: mine), call: Track(base: apart, lines: Self.talk(words: 8)))
        #expect(shown.map(\.text) == mine.map(\.text))
        for (line, said) in zip(shown, mine) { #expect(line.second <= said.endMilliseconds / 1_000 + 15) }
    }

    /// A quick answer shows when the call is silent, although it is too short to compare.
    @Test func aShortAnswerShowsBetweenTheCallsWords() {
        let call = [Self.segment(1_000, 4_000, "Can you send the budget to the team today?")]
        let shown = Self.shown(
            me: Track(base: 0, lines: [Self.segment(4_300, 4_900, "Sure, will do.")]), call: Track(base: 0, lines: call)
        )
        #expect(shown.map(\.text) == ["Sure, will do."])
    }

    @Test func aLineWaitsUntilTheCallIsTranscribedPastItsEnd() {
        let bleed = BleedDetector(route: .speakers)
        var filter = CaptionEchoFilter()
        filter.add(Self.segment(8_000, 11_200, "I will send the budget on Monday"), onSpeakers: true)
        filter.callTranscribed(0..<11_000)
        #expect(filter.take(checkedBy: bleed, callRecording: true).isEmpty)
        filter.callTranscribed(0..<22_000)
        #expect(filter.take(checkedBy: bleed, callRecording: true).count == 1)
        #expect(filter.take(checkedBy: bleed, callRecording: true).isEmpty, "a line shows once")
    }

    enum Hole: CaseIterable { case notRecordedYet, tapRebuilt, windowFailed, tapGone }

    /// Where the call was not recorded or not transcribed, nothing can tell an echo from the person: the line goes.
    @Test(arguments: Hole.allCases) func aLineTheCallCannotAnswerForNeverShows(hole: Hole) {
        let bleed = BleedDetector(route: .speakers)
        var filter = CaptionEchoFilter()
        filter.add(Self.segment(5_000, 7_000, "I will send the budget on Monday"), onSpeakers: true)
        switch hole {
        case .notRecordedYet: filter.callTranscribed(6_000..<33_000)
        case .tapRebuilt:
            filter.callTranscribed(0..<33_000)
            filter.callMissing(5_500..<6_000)
            filter.callMissing(9_000..<9_100)
        case .windowFailed: filter.callTranscribed(11_000..<33_000)
        case .tapGone: filter.callTranscribed(0..<33_000)
        }
        #expect(filter.take(checkedBy: bleed, callRecording: hole != .tapGone).isEmpty)
        // Dropped for good, not waiting.
        filter.callTranscribed(0..<33_000)
        var fresh = CaptionEchoFilter()
        fresh.callTranscribed(0..<33_000)
        fresh.add(Self.segment(5_000, 7_000, "I will send the budget on Monday"), onSpeakers: true)
        #expect(filter.take(checkedBy: bleed, callRecording: true).isEmpty)
        #expect(fresh.take(checkedBy: bleed, callRecording: true).count == 1)
    }

    /// A hole answers only for the words said in it: what the person said before and after it shows.
    @Test func aHoleDropsOnlyTheLinesItOverlaps() {
        let bleed = BleedDetector(route: .speakers)
        var filter = CaptionEchoFilter()
        let lines = [
            Self.segment(1_000, 3_000, "I will send the budget"), Self.segment(7_000, 8_001, "ends in the hole"),
            Self.segment(8_010, 8_010, "in it"), Self.segment(8_024, 9_000, "starts in it"),
            Self.segment(8_025, 9_000, "Jon has the draft already"),
        ]
        for line in lines { filter.add(line, onSpeakers: true) }
        filter.callMissing(8_000..<8_025)
        filter.callTranscribed(0..<11_000)
        #expect(filter.take(checkedBy: bleed, callRecording: true) == [lines[0], lines[4]])
        // A hole is kept for as long as a line can wait.
        filter.callMissing(100_000..<100_100)
        filter.add(Self.segment(8_010, 8_500, "late"), onSpeakers: true)
        #expect(filter.take(checkedBy: bleed, callRecording: true).isEmpty)
    }

    /// A window that failed, or a session that was opened again, costs only the lines it left without an answer.
    @Test func aNewStretchKeepsTheAnswersOfTheLastOne() {
        let bleed = BleedDetector(route: .speakers)
        var filter = CaptionEchoFilter()
        filter.callTranscribed(0..<0)
        filter.callTranscribed(0..<11_000)
        filter.callTranscribed(22_000..<22_000)
        let lines = [
            Self.segment(1_000, 3_000, "I will send the budget"), Self.segment(10_500, 11_500, "half answered"),
            Self.segment(15_000, 16_000, "not answered"), Self.segment(23_000, 24_000, "Jon has the draft"),
        ]
        for line in lines { filter.add(line, onSpeakers: true) }
        #expect(filter.take(checkedBy: bleed, callRecording: true) == [lines[0]])
        filter.callTranscribed(22_000..<33_000)
        #expect(filter.take(checkedBy: bleed, callRecording: true) == [lines[3]])
    }

    /// Off the speakers a line shows at once, but never before an earlier one that still waits.
    @Test func linesKeepTheOrderTheyWereSaidIn() {
        let bleed = BleedDetector(route: .headphones)
        var filter = CaptionEchoFilter()
        filter.add(Self.segment(1_000, 2_000, "fine by me"), onSpeakers: true)
        filter.add(Self.segment(3_000, 4_000, "let us start"), onSpeakers: false)
        #expect(filter.take(checkedBy: bleed, callRecording: true).isEmpty)
        filter.callTranscribed(0..<11_000)
        #expect(filter.take(checkedBy: bleed, callRecording: true).map(\.text) == ["fine by me", "let us start"])
        filter.add(Self.segment(12_000, 13_000, "next point"), onSpeakers: false)
        #expect(filter.take(checkedBy: bleed, callRecording: true).map(\.text) == ["next point"])
    }

    /// A call track that never gets anywhere holds a line for 30 s of speech, not for the whole meeting.
    @Test func aStuckCallTrackHoldsNothingForLong() {
        let bleed = BleedDetector(route: .speakers)
        var filter = CaptionEchoFilter()
        filter.add(Self.segment(1_000, 2_000, "fine by me"), onSpeakers: true)
        filter.add(Self.segment(31_000, 31_999, "let us start"), onSpeakers: false)
        #expect(filter.take(checkedBy: bleed, callRecording: true).isEmpty)
        filter.add(Self.segment(31_999, 32_000, "now"), onSpeakers: false)
        #expect(filter.take(checkedBy: bleed, callRecording: true).map(\.text) == ["let us start", "now"])
    }

    @Test func clearForgetsTheWaitingLines() {
        let bleed = BleedDetector(route: .speakers)
        var filter = CaptionEchoFilter()
        filter.add(Self.segment(1_000, 2_000, "fine by me"), onSpeakers: true)
        filter.clear()
        filter.callTranscribed(0..<11_000)
        #expect(filter.take(checkedBy: bleed, callRecording: true).isEmpty)
        #expect(!String(reflecting: filter).contains("fine"))
    }
}
