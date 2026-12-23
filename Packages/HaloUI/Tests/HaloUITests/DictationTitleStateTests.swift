import Foundation
import Testing

@testable import HaloUI

/// The short title Halo wrote in the Dictations list and detail (add-notes-ai D17).
@Suite struct DictationTitleStateTests {
    private static let date = Date(timeIntervalSince1970: 1_796_306_520)
    private static let clock = DictationsClock(
        now: date.addingTimeInterval(3_600), locale: Locale(identifier: "en_GB"),
        timeZone: TimeZone(secondsFromGMT: 0)!)
    private static let words = "please move the dentist appointment to next week"

    private func row(_ title: String?, preview: String = words, app: String? = "Notes") -> DictationRowState {
        DictationsViewState.row(
            DictationRowInput(id: "a", createdAt: Self.date, preview: preview, appName: app, writtenTitle: title),
            showFineness: false, clock: Self.clock)
    }

    private func detail(_ title: String?, status: DictationItemStatus = .done) -> DictationDetailState {
        DictationsViewState.detail(
            DictationDetailInput(
                id: "a", createdAt: Self.date, rawText: Self.words, status: status, outcome: .inserted,
                appName: "Notes", writtenTitle: title),
            showFineness: false, clock: Self.clock)
    }

    @Test func aWrittenTitleLeadsTheRowAndTheWordsStayUnderIt() {
        let state = row("Moving the dentist appointment")
        #expect(state.title == "Moving the dentist appointment")
        #expect(state.caption == "Notes \u{00B7} \(Self.words)")
        #expect(state.menu.contains(.removeTitle))
        #expect(row("Moving the dentist appointment", app: nil).caption == Self.words)
    }

    @Test func voiceOverReadsTheTitleBeforeTheWords() throws {
        let label = row("Moving the dentist appointment").accessibilityLabel
        let title = try #require(label.range(of: "Moving the dentist appointment"))
        let words = try #require(label.range(of: Self.words))
        #expect(title.lowerBound < words.lowerBound)
    }

    @Test func aRowWithoutATitleIsAsItWas() {
        for title in [nil, ""] as [String?] {
            let state = row(title)
            #expect(state.title == Self.words)
            #expect(state.caption == "Notes")
            #expect(!state.menu.contains(.removeTitle))
        }
    }

    @Test func noTitleStandsOverARowWithoutWords() {
        let state = row("Moving the dentist appointment", preview: "")
        #expect(state.writtenTitle == nil)
        #expect(state.title == DictationsCopy.audioOnly)
        #expect(!state.menu.contains(.removeTitle))
    }

    @Test func theDetailHeadsWithTheTitleAndMovesTheDayToTheMetaLine() {
        let plain = detail(nil)
        #expect(plain.heading == plain.title)
        #expect(plain.writtenTitleNote == nil)

        let titled = detail("Moving the dentist appointment")
        #expect(titled.heading == "Moving the dentist appointment")
        #expect(titled.headingMeta.hasPrefix(plain.title))
        #expect(titled.writtenTitleNote == "Title written on this Mac")
    }

    @Test func anUntranscribedDictationShowsNoTitle() {
        #expect(detail("Moving the dentist appointment", status: .untranscribed).writtenTitle == nil)
    }
}
