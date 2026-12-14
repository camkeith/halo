import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// Slash commands and ⌘K (design D11).
@Suite(.serialized) @MainActor struct SlashCommandTests {
    final class Calls {
        var commands: [SlashCommand] = []
    }

    private func editor(_ text: String = "", calls: Calls = Calls()) -> EditorHarness {
        let harness = EditorHarness(text: text)
        harness.textView.completionSource = CompletionSource(notes: {
            [NoteCandidate(title: "Target"), NoteCandidate(title: "Other")]
        })
        harness.textView.onSlashCommand = { calls.commands.append($0) }
        return harness
    }

    private func type(_ text: String, into view: HaloTextView) {
        for character in text {
            view.insertText(String(character), replacementRange: view.selectedRange())
        }
    }

    @Test func slashCommandScenario() {
        let harness = editor("First line\n")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 11, length: 0))
        type("/check", into: view)
        #expect(view.completion?.rows.first?.title == "Checklist")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "First line\n- [ ] ")
        #expect(view.selectedRange() == NSRange(location: 17, length: 0))
        #expect(view.completion?.isActive == false)
    }

    @Test func everyCommandsMarkdown() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 5)))
        let range = NSRange(location: 0, length: 3)
        func text(_ command: SlashCommand, lineStart: Bool = true) -> String {
            command.edit(replacing: range, atLineStart: lineStart, now: now).text
        }
        #expect(text(.heading1) == "# ")
        #expect(text(.heading2) == "## ")
        #expect(text(.heading3) == "### ")
        #expect(text(.bulletedList) == "- ")
        #expect(text(.numberedList) == "1. ")
        #expect(text(.checklist) == "- [ ] ")
        #expect(text(.quote) == "> ")
        #expect(text(.callout) == "> [!note]\n> ")
        #expect(text(.codeBlock) == "```\n\n```")
        #expect(SlashCommand.codeBlock.edit(replacing: range, atLineStart: true, now: now).caret == 4)
        #expect(text(.table) == "| Column 1 | Column 2 |\n| --- | --- |\n|  |  |")
        #expect(SlashCommand.table.edit(replacing: range, atLineStart: true, now: now).caret == 40)
        #expect(text(.divider) == "---\n")
        #expect(text(.divider, lineStart: false) == "\n\n---\n")
        #expect(text(.linkToNote) == "[[")
        #expect(text(.insertTemplate) == "")
        #expect(
            SlashCommand.insertTemplate.edit(replacing: range, atLineStart: true, now: now).command == .insertTemplate)
        #expect(text(.todaysDate) == "2026-12-07")
        // The Mac's hour cycle (CLOCK TIMES), never a fixed `HH:mm`.
        #expect(
            text(.currentTime)
                == MomentFormat.clockTime(date: now, calendar: .current, locale: .autoupdatingCurrent))
        #expect(text(.heading2, lineStart: false) == "\n## ")
        #expect(
            SlashCommand.allCases.map(\.title) == [
                "Heading 1", "Heading 2", "Heading 3", "Bulleted List", "Numbered List", "Checklist", "Quote",
                "Callout",
                "Code Block", "Table", "Divider", "Link to Note", "Insert Template\u{2026}", "Today's Date",
                "Current Time",
            ])
    }

    @Test func filteringByTyping() {
        #expect(SlashCommand.matching("head") == [.heading1, .heading2, .heading3])
        #expect(SlashCommand.matching("list").prefix(2) == [.bulletedList, .numberedList])
        #expect(SlashCommand.matching("zzz").isEmpty)
        #expect(SlashCommand.matching("").count == SlashCommand.allCases.count)
    }

    @Test func linkToNoteOpensTheLinkList() {
        let harness = editor()
        let view = harness.textView
        type("/link", into: view)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "[[")
        #expect(view.completion?.context?.trigger == .link(query: ""))
    }

    @Test func insertTemplateAsksTheApp() {
        let calls = Calls()
        let harness = editor(calls: calls)
        let view = harness.textView
        type("/templ", into: view)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "")
        #expect(calls.commands == [.insertTemplate])
    }

    @Test func slashMidWordInsertsASlash() {
        let harness = editor()
        let view = harness.textView
        type("and/or", into: view)
        #expect(view.string == "and/or")
        #expect(view.completion?.isActive == false)
        #expect(!view.completionPanel.isVisible)
    }

    @Test func commandKWithASelection() throws {
        let harness = editor("see selection", calls: Calls())
        let view = harness.textView
        view.load("see selection", runs: [EditorTaintRun(start: 4, end: 13, label: .thirdParty)])
        view.setSelectedRange(NSRange(location: 4, length: 9))
        let item = NSMenuItem(title: "Link\u{2026}", action: #selector(HaloTextView.formatLink(_:)), keyEquivalent: "k")
        #expect(view.validateUserInterfaceItem(item))
        view.formatLink(nil)
        #expect(view.string == "see [[|selection]]")
        #expect(view.selectedRange() == NSRange(location: 6, length: 0))
        #expect(view.completion?.context?.trigger == .link(query: ""))
        type("Tar", into: view)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "see [[Target|selection]]")
        #expect(view.selectedRange() == NSRange(location: 24, length: 0))
        // The display text keeps its provenance.
        #expect(view.taintRuns == [EditorTaintRun(start: 13, end: 22, label: .thirdParty)])
    }

    @Test func commandKWithNoSelectionIsNotHandled() {
        let harness = editor("see selection")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 4, length: 0))
        let item = NSMenuItem(title: "Link\u{2026}", action: #selector(HaloTextView.formatLink(_:)), keyEquivalent: "k")
        #expect(!view.validateUserInterfaceItem(item))
        view.formatLink(nil)
        #expect(view.string == "see selection")
        #expect(view.completion?.isActive == false)
    }
}
