import Foundation
import HaloCore
import Testing

@testable import HaloUI

/// The words behind the live captions card (add-notch-meetings D13).
@Suite struct MeetingCaptionTailTests {
    private typealias Row = MeetingCaptionTail.Row

    private static func update(
        _ confirmed: [LiveTranscriptSegment] = [], volatile: String = "", through: Int = 0, from: Int? = nil
    ) -> LiveTranscriptUpdate {
        LiveTranscriptUpdate(
            confirmed: confirmed, volatile: volatile, speech: [], transcribed: 0..<through,
            volatileStartMilliseconds: from)
    }

    private static func said(_ text: String, _ start: Int = 0, _ end: Int? = nil) -> LiveTranscriptSegment {
        LiveTranscriptSegment(startMilliseconds: start, endMilliseconds: end ?? start + 500, text: text)
    }

    @Test func oneSideGrowsUpdateByUpdate() {
        var tail = MeetingCaptionTail()
        #expect(tail.rows.isEmpty)
        tail.apply(Self.update([Self.said("Good morning")]), of: .others)
        tail.apply(Self.update([Self.said("everyone.", 600)]), of: .others)
        #expect(tail.rows == [Row(speaker: .others, text: "Good morning everyone.")])
        // An update without words changes nothing.
        tail.apply(Self.update(through: 11_000), of: .me)
        #expect(tail.rows.count == 1)
    }

    @Test func tentativeWordsAreReplacedByTheConfirmedOnes() {
        var tail = MeetingCaptionTail()
        tail.apply(Self.update(volatile: "send the bug it", through: 11_000), of: .me)
        #expect(tail.rows == [Row(speaker: .me, text: "send the bug it")])
        tail.apply(Self.update([Self.said("Send the budget", 11_200)], volatile: "to", through: 22_000), of: .me)
        #expect(tail.rows == [Row(speaker: .me, text: "Send the budget to")])
        tail.apply(Self.update([Self.said("to Jon.", 22_100)], through: 33_000), of: .me)
        #expect(tail.rows == [Row(speaker: .me, text: "Send the budget to Jon.")])
    }

    /// One update a second of a side that never stops talking, as the live engine sends them: 11 s of words at once,
    /// first 13 s after the track opened, and the same tentative words until the next block. `delay` is how much later
    /// the card gets them.
    private static func talking(_ word: String, second: Int, opened: Int, delay: Int) -> LiveTranscriptUpdate {
        let own = second - opened - delay
        guard own >= 13 else { return update() }
        let block = (own - 13) / 11
        let from = (opened + block * 11) * 1_000
        let segments = (0..<4).map { said("\(word)\(block)\($0)", from + $0 * 2_750, from + $0 * 2_750 + 2_700) }
        return update(
            (own - 13) % 11 == 0 ? segments : [], volatile: "\(word) tail", through: from + 11_000)
    }

    /// Both sides talk without a break. The rows keep their places, whenever the two tracks opened and however long
    /// Me's words wait for the call's.
    @Test(arguments: [0, 2, 5, 10], [0, 1, 3, 11]) func crosstalkNeverSwapsTheRows(opened: Int, delay: Int) {
        var tail = MeetingCaptionTail()
        var orders: [[MeetingSpeaker]] = []
        for second in 1...120 {
            tail.apply(Self.talking("call", second: second, opened: opened, delay: 0), of: .others)
            tail.apply(Self.talking("mine", second: second, opened: 0, delay: delay), of: .me)
            let order = tail.rows.map(\.speaker)
            if order.count == 2, orders.last != order { orders.append(order) }
        }
        #expect(orders.count == 1, "\(orders)")
    }

    @Test func theLatestTurnIsLast() {
        var tail = MeetingCaptionTail()
        func order() -> [MeetingSpeaker] { tail.rows.map(\.speaker) }
        tail.apply(Self.update([Self.said("One", 1_000, 2_000)], through: 11_000), of: .me)
        tail.apply(Self.update([Self.said("Two", 1_500, 10_000)], through: 11_000), of: .others)
        #expect(order() == [.me, .others])
        // A pause for breath is no new turn, however late the words arrive; from 3 s of silence on it is one.
        tail.apply(Self.update([Self.said("and", 4_999, 5_500)], through: 44_000), of: .me)
        #expect(order() == [.me, .others])
        tail.apply(Self.update([Self.said("Again", 8_500, 9_000)], through: 44_000), of: .me)
        #expect(order() == [.others, .me])
        // The same turn goes on in the next block, and the order holds.
        tail.apply(Self.update([Self.said("still", 11_500, 12_500)], through: 44_000), of: .others)
        #expect(order() == [.others, .me])
        // Tentative words start after the stretch transcribed so far, so they can open a turn before they are
        // confirmed. The same ones again, or words that only went away, are no turn.
        tail.apply(Self.update(volatile: "so then", through: 44_000), of: .others)
        #expect(order() == [.me, .others])
        tail.apply(Self.update([Self.said("Yes", 45_000)], through: 55_000), of: .me)
        #expect(order() == [.others, .me])
        tail.apply(Self.update(volatile: "so then", through: 44_000), of: .others)
        tail.apply(Self.update(through: 55_000), of: .others)
        #expect(order() == [.others, .me])
        #expect(tail.rows.first?.text == "Two still")
    }

    /// Two turns that begin within the same 2 s of tentative words stand in the order they began, whichever side's
    /// update comes first.
    @Test(arguments: [false, true]) func turnsThatBeginTogetherStandInTheirOrder(meFirst: Bool) {
        var tail = MeetingCaptionTail()
        let mine = Self.update(volatile: "I can", through: 11_000, from: 12_400)
        let theirs = Self.update(volatile: "so who", through: 11_000, from: 11_300)
        tail.apply(meFirst ? mine : theirs, of: meFirst ? .me : .others)
        tail.apply(meFirst ? theirs : mine, of: meFirst ? .others : .me)
        #expect(tail.rows.map(\.speaker) == [.others, .me])
    }

    @Test func longTextIsCutAtAWordAndStaysUnderTheLimit() throws {
        var tail = MeetingCaptionTail()
        let words = (1...200).map { "word\($0)" }
        for (index, word) in words.enumerated() {
            tail.apply(Self.update([Self.said(word, index * 1_000)], volatile: "maybe\(index)"), of: .others)
            let text = try #require(tail.rows.first?.text)
            #expect(text.count <= MeetingCaptionTail.limit)
            #expect(text.hasSuffix("\(word) maybe\(index)"))
            #expect(text.hasPrefix("word"), "cut inside a word: \(text.prefix(12))")
        }
        // Not re-cut at every word: the start holds over most updates, so the card's lines stay put.
        var starts = Set<Substring>()
        for index in 200..<220 {
            tail.apply(Self.update([Self.said("word\(index)", index * 1_000)]), of: .others)
            starts.insert(try #require(tail.rows.first?.text.split(separator: " ").first))
        }
        #expect(starts.count <= 4)
    }

    /// A very long tentative stretch, a word longer than the limit, a language without spaces and line breaks.
    @Test func hostileTextNeitherOverflowsNorBreaksTheLine() throws {
        var tail = MeetingCaptionTail()
        tail.apply(Self.update([Self.said("Before.")], volatile: String(repeating: "so ", count: 400)), of: .me)
        #expect(try #require(tail.rows.first?.text).count <= MeetingCaptionTail.limit)
        tail.clear()
        tail.apply(Self.update([Self.said(String(repeating: "a", count: 500))]), of: .me)
        #expect(try #require(tail.rows.first?.text).count <= MeetingCaptionTail.limit)
        tail.clear()
        tail.apply(
            Self.update([Self.said(String(repeating: "\u{4F1A}\u{8BAE}", count: 300))], volatile: "\u{597D}"),
            of: .others)
        #expect(try #require(tail.rows.first?.text).hasSuffix("\u{597D}"))
        #expect(try #require(tail.rows.first?.text).count <= MeetingCaptionTail.limit)
        tail.clear()
        tail.apply(Self.update([Self.said("  one\n\ntwo\t"), Self.said("\n")], volatile: " three "), of: .others)
        #expect(tail.rows == [Row(speaker: .others, text: "one two three")])
    }

    @Test func clearForgetsEverything() {
        var tail = MeetingCaptionTail()
        tail.apply(Self.update([Self.said("Hello")], volatile: "there"), of: .me)
        tail.apply(Self.update([Self.said("Hi", 9_000)]), of: .others)
        tail.clear()
        #expect(tail == MeetingCaptionTail())
        #expect(tail.rows.isEmpty)
        #expect(!String(reflecting: tail).contains("Hello"))
    }
}
