import AppKit
import CoreText
import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// A turn by a speaker with a Hebrew or Arabic name in an English meeting (add-meeting-speakers round 5): the name is
/// isolated in both exports, so the PDF line still reads left to right with the time first.
@MainActor @Suite struct MeetingExportBidiTests {
    private func meeting(speaker: String) throws -> MeetingViewState {
        var state = MeetingViewState.make(MeetingFixtures.input(.final))
        let index = try #require(
            state.items.firstIndex { if case .row(let row) = $0 { row.showsSpeaker } else { false } })
        if case .row(var row) = state.items[index] {
            row.speakerName = speaker
            state.items[index] = .row(row)
        }
        return state
    }

    @Test(arguments: ["\u{05D3}\u{05D5}\u{05D3}", "\u{0639}\u{0644}\u{064A}", "\u{200F}Jon"])
    func aRightToLeftNameKeepsThePDFLineInOrder(_ speaker: String) throws {
        let text = MeetingExport.pdfText(try meeting(speaker: speaker), summary: nil)
        let string = text.string as NSString
        let name = string.range(of: MeetingSpeakerNames.isolated(speaker))
        try #require(name.location != NSNotFound, "the name is not isolated in the PDF")
        let paragraph = string.paragraphRange(for: name)
        let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: paragraph))
        // The time opens the paragraph; drawn left to right it sits at the line's start, before the name.
        let timeOffset = CTLineGetOffsetForStringIndex(line, 0, nil)
        let nameOffset = CTLineGetOffsetForStringIndex(line, name.location - paragraph.location + 1, nil)
        #expect(timeOffset < 1, "the time does not start the line: \(timeOffset)")
        #expect(nameOffset > timeOffset, "the name is drawn before the time: \(nameOffset)")
    }

    @Test func theMarkdownNameIsIsolated() throws {
        let markdown = MeetingExport.markdown(try meeting(speaker: "\u{05D3}\u{05D5}\u{05D3}"), summary: nil)
        #expect(markdown.contains("**\u{2068}\u{05D3}\u{05D5}\u{05D3}\u{2069}** "))
    }
}
