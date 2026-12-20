import Foundation
import Testing

@testable import HaloUI

@Suite struct MeetingSummaryViewStateTests {
    private func action(_ id: String, _ status: MeetingActionStatus, phrase: String? = nil, day: String? = nil)
        -> MeetingActionState
    {
        .init(line: .init(id: id, text: id, anchors: []), status: status, duePhrase: phrase, dueDay: day)
    }

    @Test func actionItemsAreGroupedByStatus() {
        let state = ActionItemsViewState(
            rows: [
                action("a", .done), action("b", .open), action("c", .waiting), action("d", .open, day: "2026-12-20"),
                action("e", .open, day: "2026-12-18"),
            ].map { .init(action: $0, meetingID: "m", meeting: "Planning") })
        #expect(state.groups.map(\.status) == [.open, .waiting, .done])
        // Dated items first, the nearest day on top.
        #expect(state.groups.map { $0.rows.map(\.id) } == [["e", "d", "b"], ["c"], ["a"]])
    }

    @Test func aDueDateShowsItsDayAndAVaguePhraseItsWords() {
        let locale = Locale(identifier: "en_US")
        #expect(action("a", .open, phrase: "by Friday", day: "2026-12-18").dueLabel(locale: locale) == "Fri, Dec 18")
        #expect(action("a", .open, phrase: "soon").dueLabel(locale: locale) == "\u{201C}soon\u{201D}")
        #expect(action("a", .open).dueLabel(locale: locale) == nil)
        #expect(MeetingActionState.date("2026-12-18").map(MeetingActionState.day) == "2026-12-18")
        #expect(MeetingActionState.date("soon") == nil)
    }

    @Test func aCitationWithoutItsWordsSaysSo() {
        let lost = MeetingSummaryAnchor(id: "1", segmentIDs: [], startMilliseconds: 724_000, quote: nil)
        #expect(!lost.isAvailable && lost.help == MeetingSummaryViewState.citationUnavailable)
        let held = MeetingSummaryAnchor(id: "1", segmentIDs: ["s"], startMilliseconds: 724_000, quote: "Me: Yes.")
        #expect(held.isAvailable && held.help == "Me: Yes." && held.accessibilityLabel.contains("12:04"))
    }

    /// Only a summary without any line says that nothing is in it. A missing section is just left out.
    @Test func onlyASummaryWithoutLinesIsEmpty() {
        let line = MeetingSummaryLineState(id: "1", text: "Ship on Thursday", anchors: [])
        func content(
            overview: [MeetingSummaryLineState] = [], suggestions: [MeetingActionState] = []
        ) -> MeetingSummaryViewState.Content {
            .init(overview: overview, decisions: [], actions: [], suggestions: suggestions, topics: [], hallmark: "")
        }
        #expect(content().isEmpty)
        #expect(!content(overview: [line]).isEmpty)
        #expect(!content(suggestions: [.init(line: line)]).isEmpty)
    }
}
