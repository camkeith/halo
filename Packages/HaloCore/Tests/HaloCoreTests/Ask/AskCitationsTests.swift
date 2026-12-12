import Foundation
import HaloCore
import Testing

@Suite struct AskCitationsTests {
    @Test func inventedNumberStaysText() {
        let citations = AskCitations("You promised the deck [2]. Also [9].", passages: [1, 2, 3, 4, 5])
        #expect(citations.cited == [2])
        #expect(
            citations.runs == [
                .text("You promised the deck "), .anchor(number: 1, passage: 2), .text(". Also [9]."),
            ])
    }

    @Test func groupsAndDuplicates() {
        let citations = AskCitations("Both [2, 2] and [1,3].", passages: [1, 2, 3])
        #expect(citations.cited == [2, 1, 3])
        #expect(
            citations.runs == [
                .text("Both "), .anchor(number: 1, passage: 2), .text(" and "), .anchor(number: 2, passage: 1),
                .anchor(number: 3, passage: 3), .text("."),
            ])
    }

    @Test func mixedGroupKeepsTheInventedNumberAsText() {
        let citations = AskCitations("See [1, 9].", passages: [1])
        #expect(citations.runs == [.text("See "), .anchor(number: 1, passage: 1), .text("[9]"), .text(".")].merged)
    }

    @Test func codeSpansAreIgnored() {
        let text = "Use `array[1]` and\n```\nlet x = y[2]\n```\nthen [1]."
        let citations = AskCitations(text, passages: [1, 2])
        #expect(citations.cited == [1])
        #expect(citations.runs.last == .text("."))
        #expect(citations.runs.first == .text("Use `array[1]` and\n```\nlet x = y[2]\n```\nthen "))
    }

    @Test func renumbersByFirstUse() {
        let citations = AskCitations("Late [4] early [1] late again [4].", passages: [1, 2, 3, 4])
        #expect(citations.cited == [4, 1])
        #expect(
            citations.runs.filter { if case .anchor = $0 { true } else { false } } == [
                .anchor(number: 1, passage: 4), .anchor(number: 2, passage: 1), .anchor(number: 1, passage: 4),
            ])
    }

    @Test func fragmentsShareTheReplyNumbering() {
        let reply = "First [3].\n\nSecond [1]."
        let citations = AskCitations(reply, passages: [1, 3])
        #expect(citations.runs(for: "Second [1].") == [.text("Second "), .anchor(number: 2, passage: 1), .text(".")])
    }

    @Test func notCitations() {
        for text in ["[a]", "[]", "[0]", "[1 2]", "[1,]", "array [", "[12x]"] {
            #expect(AskCitations(text, passages: [1, 2, 12]).cited.isEmpty, "\(text)")
            #expect(AskCitations(text, passages: [1, 2, 12]).runs == [.text(text)], "\(text)")
        }
    }
}

extension [AskCitations.Run] {
    /// Adjacent text runs joined, as the parser emits them.
    fileprivate var merged: [AskCitations.Run] {
        var result: [AskCitations.Run] = []
        for run in self {
            if case .text(let next) = run, case .text(let previous) = result.last {
                result[result.count - 1] = .text(previous + next)
            } else {
                result.append(run)
            }
        }
        return result
    }
}
