import Foundation
import Testing

@testable import HaloUI

/// The words behind the live captions card (add-notch-meetings D13).
@Suite struct MeetingCaptionTailTests {
    private typealias Row = MeetingCaptionTail.Row

    @Test func oneSideGrowsWordByWord() {
        var tail = MeetingCaptionTail()
        #expect(tail.rows.isEmpty)
        tail.apply(speaker: .others, confirmed: ["Good morning"], volatile: "", at: 1_000)
        tail.apply(speaker: .others, confirmed: ["everyone."], volatile: "", at: 2_000)
        #expect(tail.rows == [Row(speaker: .others, text: "Good morning everyone.")])
        // An update without words changes nothing.
        tail.apply(speaker: .me, confirmed: [], volatile: "", at: 3_000)
        #expect(tail.rows.count == 1)
    }

    @Test func tentativeWordsAreReplacedByTheConfirmedOnes() {
        var tail = MeetingCaptionTail()
        tail.apply(speaker: .me, confirmed: [], volatile: "send the bug it", at: 1_000)
        #expect(tail.rows == [Row(speaker: .me, text: "send the bug it")])
        tail.apply(speaker: .me, confirmed: ["Send the budget"], volatile: "to", at: 2_000)
        #expect(tail.rows == [Row(speaker: .me, text: "Send the budget to")])
        tail.apply(speaker: .me, confirmed: ["to Jon."], volatile: "", at: 3_000)
        #expect(tail.rows == [Row(speaker: .me, text: "Send the budget to Jon.")])
    }

    @Test func theLatestTurnIsLastAndCrosstalkDoesNotSwapTheRows() {
        var tail = MeetingCaptionTail()
        tail.apply(speaker: .me, confirmed: ["One"], volatile: "", at: 1_000)
        tail.apply(speaker: .others, confirmed: ["Two"], volatile: "", at: 2_000)
        #expect(tail.rows.map(\.speaker) == [.me, .others])
        // Both keep talking: the order holds at every update.
        for second in 3...8 {
            tail.apply(speaker: .me, confirmed: ["more"], volatile: "", at: second * 1_000)
            #expect(tail.rows.map(\.speaker) == [.me, .others])
            tail.apply(speaker: .others, confirmed: ["words"], volatile: "", at: second * 1_000 + 500)
            #expect(tail.rows.map(\.speaker) == [.me, .others])
        }
        // A pause for breath is no new turn; from the gap on it is.
        tail.apply(speaker: .me, confirmed: ["and"], volatile: "", at: 10_999)
        #expect(tail.rows.map(\.speaker) == [.me, .others])
        // Me was silent, then speaks again: a new turn, so it moves last.
        tail.apply(speaker: .me, confirmed: ["Again"], volatile: "", at: 20_000)
        #expect(tail.rows.map(\.speaker) == [.others, .me])
        // Words that only went away are no turn.
        tail.apply(speaker: .others, confirmed: [], volatile: "hm", at: 30_000)
        tail.apply(speaker: .me, confirmed: ["Yes"], volatile: "", at: 40_000)
        #expect(tail.rows.map(\.speaker) == [.others, .me])
    }

    @Test func longTextIsCutAtAWordAndStaysUnderTheLimit() throws {
        var tail = MeetingCaptionTail()
        let words = (1...200).map { "word\($0)" }
        for (index, word) in words.enumerated() {
            tail.apply(speaker: .others, confirmed: [word], volatile: "maybe\(index)", at: index * 1_000)
            let text = try #require(tail.rows.first?.text)
            #expect(text.count <= MeetingCaptionTail.limit)
            #expect(text.hasSuffix("\(word) maybe\(index)"))
            #expect(text.hasPrefix("word"), "cut inside a word: \(text.prefix(12))")
        }
        // Not re-cut at every word: the start holds over most updates, so the card's lines stay put.
        var starts = Set<Substring>()
        for index in 200..<220 {
            tail.apply(speaker: .others, confirmed: ["word\(index)"], volatile: "", at: index * 1_000)
            starts.insert(try #require(tail.rows.first?.text.split(separator: " ").first))
        }
        #expect(starts.count <= 4)
    }

    /// A very long tentative stretch, a word longer than the limit, a language without spaces and line breaks.
    @Test func hostileTextNeitherOverflowsNorBreaksTheLine() throws {
        var tail = MeetingCaptionTail()
        tail.apply(speaker: .me, confirmed: ["Before."], volatile: String(repeating: "so ", count: 400), at: 0)
        #expect(try #require(tail.rows.first?.text).count <= MeetingCaptionTail.limit)
        tail.clear()
        tail.apply(speaker: .me, confirmed: [String(repeating: "a", count: 500)], volatile: "", at: 0)
        #expect(try #require(tail.rows.first?.text).count <= MeetingCaptionTail.limit)
        tail.clear()
        tail.apply(
            speaker: .others, confirmed: [String(repeating: "\u{4F1A}\u{8BAE}", count: 300)], volatile: "\u{597D}",
            at: 0)
        #expect(try #require(tail.rows.first?.text).hasSuffix("\u{597D}"))
        #expect(try #require(tail.rows.first?.text).count <= MeetingCaptionTail.limit)
        tail.clear()
        tail.apply(speaker: .others, confirmed: ["  one\n\ntwo\t", "\n"], volatile: " three ", at: 0)
        #expect(tail.rows == [Row(speaker: .others, text: "one two three")])
    }

    @Test func clearForgetsEverything() {
        var tail = MeetingCaptionTail()
        tail.apply(speaker: .me, confirmed: ["Hello"], volatile: "there", at: 1_000)
        tail.apply(speaker: .others, confirmed: ["Hi"], volatile: "", at: 9_000)
        tail.clear()
        #expect(tail == MeetingCaptionTail())
        #expect(tail.rows.isEmpty)
        #expect(!String(reflecting: tail).contains("Hello"))
    }
}
