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

    /// The spec's "Slash command": the checklist goes where `BlockEdits` puts a block from that empty line, with
    /// the blank line that keeps "First line" a paragraph (add-notes-live-editing D2).
    @Test func slashCommandScenario() {
        let harness = editor("First line\n")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 11, length: 0))
        type("/check", into: view)
        #expect(view.completion?.rows.first?.title == "Checklist")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "First line\n\n- [ ] ")
        #expect(view.selectedRange() == NSRange(location: 18, length: 0))
        #expect(view.completion?.isActive == false)
    }

    /// Rows without a chooser keep today's Markdown; the rows with one hand the text view the component.
    @Test func everyCommandsMarkdown() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 5)))
        let range = NSRange(location: 0, length: 3)
        #expect(SlashCommand.component(.todaysDate).edit(replacing: range, now: now).text == "2026-12-07")
        // The Mac's hour cycle (CLOCK TIMES), never a fixed `HH:mm`.
        #expect(
            SlashCommand.component(.currentTime).edit(replacing: range, now: now).text
                == MomentFormat.clockTime(date: now, calendar: .current, locale: .autoupdatingCurrent))
        let template = SlashCommand.insertTemplate.edit(replacing: range, now: now)
        #expect(template.text == "" && template.command == .insertTemplate && template.component == nil)
        for component in NoteComponent.allCases where component != .todaysDate && component != .currentTime {
            let edit = SlashCommand.component(component).edit(replacing: range, now: now)
            #expect(edit.component == component && edit.text == "" && edit.range == range)
        }
        // Written on an empty note: today's markers.
        let markers: [(String, Int, String)] = [
            ("/head", 0, "# "), ("/head", 1, "## "), ("/head", 2, "### "), ("/bulleted", 0, "- "),
            ("/numbered", 0, "1. "), ("/checklist", 0, "- [ ] "), ("/quote", 0, "> \n\n"),
        ]
        for (query, down, markdown) in markers {
            let harness = editor()
            let view = harness.textView
            type(query, into: view)
            for _ in 0..<down { view.doCommand(by: #selector(NSResponder.moveDown(_:))) }
            view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(view.string == markdown, "\(query)")
        }
        #expect(
            SlashCommand.allCases.map(\.title) == [
                "Body Text", "Heading 1", "Heading 2", "Heading 3", "Bulleted List", "Numbered List", "Checklist",
                "Quote", "Callout", "Code Block", "Table", "Divider", "Link\u{2026}", "Note Link\u{2026}",
                "Image or PDF\u{2026}", "Date\u{2026}", "Today's Date", "Current Time", "Insert Template\u{2026}",
            ])
    }

    @Test func filteringByTyping() {
        #expect(
            SlashCommand.matching("head") == [.component(.heading1), .component(.heading2), .component(.heading3)])
        #expect(SlashCommand.matching("list").prefix(2) == [.component(.bulletedList), .component(.numberedList)])
        #expect(SlashCommand.matching("zzz").isEmpty)
        #expect(SlashCommand.matching("").count == SlashCommand.allCases.count)
        // In a table row only the inline items, never Insert Template….
        #expect(
            SlashCommand.matching("", inTableRow: true) == [
                .component(.link), .component(.noteLink), .component(.date), .component(.todaysDate),
                .component(.currentTime),
            ])
        #expect(SlashCommand.matching("tab", inTableRow: true).isEmpty)
    }

    /// `/divider` follows the blank-line rule (a blank line and the caret's empty line after it).
    @Test func dividerUnderAParagraph() {
        let harness = editor("Plans\n")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 6, length: 0))
        type("/divider", into: view)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "Plans\n\n---\n\n")
        #expect(view.selectedRange() == NSRange(location: 12, length: 0))
    }

    /// Note Link… opens the link editor with `/note` left as typed; `[[` still opens completion.
    @Test func noteLinkOpensTheLinkEditor() {
        let harness = editor()
        let view = harness.textView
        var opened: [(NoteComponent.Chooser, NSRange)] = []
        view.presentChooser = { chooser, anchor, _ in opened.append((chooser, anchor)) }
        type("/note", into: view)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "/note")
        #expect(opened.map(\.0) == [.noteLink])
        #expect(opened.first?.1 == NSRange(location: 0, length: 5))
        let typed = editor()
        type("[[", into: typed.textView)
        #expect(typed.textView.completion?.context?.trigger == .link(query: ""))
    }

    /// "/" in a table row lists no block component and no Insert Template….
    @Test func slashInATableRow() {
        let harness = editor("| a | b |\n| --- | --- |\n| 1 |  |")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 30, length: 0))
        type("/", into: view)
        let rows = view.completion?.rows.map(\.title) ?? []
        #expect(rows == ["Link\u{2026}", "Note Link\u{2026}", "Date\u{2026}", "Today's Date", "Current Time"])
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

    /// ⌘K with a selection opens the link editor with the selection as its Text; Done links it around the words,
    /// which keep their provenance (add-notes-live-editing D5).
    @Test func commandKWithASelection() throws {
        let harness = editor("see selection", calls: Calls())
        let view = harness.textView
        view.load("see selection", runs: [EditorTaintRun(start: 4, end: 13, label: .thirdParty)])
        view.setSelectedRange(NSRange(location: 4, length: 9))
        let item = NSMenuItem(title: "Link\u{2026}", action: #selector(HaloTextView.formatLink(_:)), keyEquivalent: "k")
        #expect(view.validateUserInterfaceItem(item))
        view.formatLink(nil)
        let controller = try #require(view.componentChoosers.linkController)
        #expect(controller.model.text == "selection")
        controller.model.target = "Tar"
        #expect(controller.model.matches.map(\.title) == ["Target"])
        controller.model.choose(try #require(controller.model.matches.first))
        controller.done()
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
