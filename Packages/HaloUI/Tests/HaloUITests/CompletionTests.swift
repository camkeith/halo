import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// Link, mention, tag and slash completion (design D11): the trigger rules, the rows and the
/// keys of the popover, through the model and through a `HaloTextView`.
@Suite(.serialized) @MainActor struct CompletionTests {
    static let blocks = [
        BlockCandidate(excerpt: "Hire two engineers", blockID: nil, range: NSRange(location: 20, length: 18)),
        BlockCandidate(excerpt: "Budget is fixed", blockID: "fix123", range: NSRange(location: 40, length: 15)),
    ]

    final class Calls {
        var ensured: [String] = []
        var created: [String] = []
    }

    static func source(_ calls: Calls = Calls()) -> CompletionSource {
        CompletionSource(
            notes: {
                [
                    NoteCandidate(title: "Roadmap Q1", folderPath: "Work"),
                    NoteCandidate(title: "Q1 plan", folderPath: "Work"),
                    NoteCandidate(title: "Robert Chen", aliases: ["Bob"]),
                ]
            },
            headings: { title in title == "Q1 plan" ? ["Hiring", "Budget"] : [] },
            blocks: { title in title == "Q1 plan" ? blocks : [] },
            tags: { ["project/alpha", "project/beta", "review"] },
            dailyTitle: { day in
                switch day {
                case .today: "2026-12-07"
                case .tomorrow: "2026-12-08"
                case .yesterday: "2026-12-06"
                }
            },
            ensureBlockID: { title, block in
                calls.ensured.append(title)
                return block.blockID ?? "ab12cd"
            })
    }

    private func context(_ text: String) -> CompletionContext? {
        CompletionModel.context(in: text as NSString, caret: (text as NSString).length)
    }

    // MARK: Trigger rules

    @Test func triggerRules() {
        #expect(context("Write to me@exa") == nil)
        #expect(context("abc#def") == nil)
        #expect(context("a/b") == nil)
        #expect(context("See [[Q1")?.trigger == .link(query: "Q1"))
        #expect(context("See ![[pic")?.trigger == .link(query: "pic"))
        #expect(context("[[Q1 plan#Hi")?.trigger == .heading(target: "Q1 plan", query: "Hi"))
        #expect(context("[[Q1 plan#^hi")?.trigger == .block(target: "Q1 plan", query: "hi"))
        #expect(context("[[Q1 plan|shown") == nil)
        #expect(context("[[Q1 plan]] and") == nil)
        #expect(context("ask @to")?.trigger == .mention(query: "to"))
        #expect(context("(@to")?.trigger == .mention(query: "to"))
        #expect(context("tagged #pro")?.trigger == .tag(query: "pro"))
        #expect(context("#")?.trigger == .tag(query: ""))
        #expect(context("##") == nil)
        #expect(context("/che")?.trigger == .slash(query: "che"))
        #expect(context("/che")?.atLineStart == true)
        #expect(context("text /che")?.atLineStart == false)
        #expect(CompletionModel.context(in: "Use `[[Q1` here", caret: 9) == nil)
        #expect(context("```\n[[Q1") == nil)
        #expect(CompletionModel.context(in: "---\ntitle: [[Q1\n---\nBody", caret: 15) == nil)
        #expect(context("Use `x` and [[Q1")?.trigger == .link(query: "Q1"))
    }

    @Test func rankingIsPrefixThenSubstring() {
        let model = CompletionModel(source: Self.source())
        model.update(text: "[[q1", caret: 4)
        #expect(model.rows.map(\.title).prefix(2) == ["Q1 plan", "Roadmap Q1"])
        #expect(model.rows.first?.detail == "Work")
        model.update(text: "[[bob", caret: 5)
        #expect(model.rows.first?.title == "Robert Chen")
        #expect(model.rows.first?.detail == "Bob")
    }

    @Test func createRow() {
        let model = CompletionModel(source: Self.source())
        model.update(text: "[[Hiring loop", caret: 13)
        #expect(model.rows.last?.title == "Create 'Hiring loop'")
        #expect(model.rows.last?.kind == .create(title: "Hiring loop"))
        model.update(text: "[[q1 plan", caret: 9)
        #expect(!model.rows.contains { if case .create = $0.kind { true } else { false } })
    }

    // MARK: Keys in the text view

    private func editor(_ calls: Calls = Calls()) -> EditorHarness {
        let harness = EditorHarness(text: "")
        harness.textView.completionSource = Self.source(calls)
        harness.textView.onCreateNote = { calls.created.append($0) }
        return harness
    }

    private func type(_ text: String, into view: HaloTextView) {
        for character in text {
            view.insertText(String(character), replacementRange: view.selectedRange())
        }
    }

    @Test func suggestionsStayOnTheDisplayBesideTheCaret() {
        let display = NSRect(x: -1200, y: 64, width: 1200, height: 780)
        let size = NSSize(width: 300, height: 220)
        for caret in [
            NSRect(x: -80, y: 80, width: 1, height: 20),
            NSRect(x: -1250, y: 790, width: 1, height: 20),
        ] {
            let frame = CompletionPanel.frame(below: caret, size: size, visible: display)
            #expect(display.contains(frame))
            #expect(!frame.intersects(caret))
        }
    }

    @Test func returnInsertsTheLink() {
        let harness = editor()
        let view = harness.textView
        type("See [[Q1", into: view)
        #expect(view.completion?.isActive == true)
        #expect(view.completionPanel.isVisible)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "See [[Q1 plan]]")
        #expect(view.selectedRange() == NSRange(location: 15, length: 0))
        #expect(view.completion?.isActive == false)
        #expect(!view.completionPanel.isVisible)
    }

    @Test func createRowInsertsAndAsksTheApp() {
        let calls = Calls()
        let harness = editor(calls)
        let view = harness.textView
        type("[[Hiring loop", into: view)
        view.completion?.select((view.completion?.rows.count ?? 1) - 1)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "[[Hiring loop]]")
        #expect(calls.created == ["Hiring loop"])
    }

    @Test func tabCompletesWithoutClosing() {
        let harness = editor()
        let view = harness.textView
        type("[[Q1", into: view)
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(view.string == "[[Q1 plan")
        #expect(view.completion?.isActive == true)
        type("#", into: view)
        #expect(view.completion?.context?.trigger == .heading(target: "Q1 plan", query: ""))
        #expect(view.completion?.rows.map(\.title) == ["Hiring", "Budget"])
    }

    @Test func escapeKeepsTheText() {
        let harness = editor()
        let view = harness.textView
        type("[[Q1", into: view)
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(view.string == "[[Q1")
        #expect(view.completion?.isActive == false)
        #expect(!view.completionPanel.isVisible)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "[[Q1\n")
    }

    @Test func arrowsMoveTheSelection() {
        let harness = editor()
        let view = harness.textView
        type("[[q1", into: view)
        view.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(view.completion?.selectedRow?.title == "Roadmap Q1")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "[[Roadmap Q1]]")
    }

    @Test func headingCandidates() {
        let harness = editor()
        let view = harness.textView
        type("[[Q1 plan#Bu", into: view)
        #expect(view.completion?.rows.map(\.title) == ["Budget"])
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "[[Q1 plan#Budget]]")
    }

    @Test func blockCandidates() {
        let calls = Calls()
        let harness = editor(calls)
        let view = harness.textView
        type("[[Q1 plan#^", into: view)
        #expect(view.completion?.rows.map(\.title) == ["Hire two engineers", "Budget is fixed"])
        #expect(view.completion?.rows.last?.detail == "^fix123")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "[[Q1 plan#^ab12cd]]")
        #expect(calls.ensured == ["Q1 plan"])

        view.load("", runs: [])
        type("[[Q1 plan#^bud", into: view)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "[[Q1 plan#^fix123]]")
        #expect(calls.ensured == ["Q1 plan"])
    }

    @Test func relativeDays() {
        let harness = editor()
        let view = harness.textView
        type("Due @", into: view)
        #expect(view.completion?.rows.prefix(3).map(\.title) == ["Today", "Tomorrow", "Yesterday"])
        #expect(view.completion?.rows.prefix(3).map(\.detail) == ["2026-12-07", "2026-12-08", "2026-12-06"])
        type("tom", into: view)
        #expect(view.completion?.rows.first?.title == "Tomorrow")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "Due [[2026-12-08]]")
    }

    @Test func mentionOfANote() {
        let harness = editor()
        let view = harness.textView
        type("ask @Rob", into: view)
        #expect(view.completion?.rows.first?.title == "Robert Chen")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "ask [[Robert Chen]]")
    }

    @Test func tagCompletion() {
        let harness = editor()
        let view = harness.textView
        type("see #proj", into: view)
        #expect(view.completion?.rows.map(\.title) == ["#project/alpha", "#project/beta", "#proj"])
        #expect(view.completion?.rows.last?.detail == "New tag")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.string == "see #project/alpha")
        #expect(view.completion?.isActive == false)
    }

    @Test func emailAndWordHashStayClosed() {
        let harness = editor()
        let view = harness.textView
        type("me@ex", into: view)
        #expect(view.completion?.isActive == false)
        type(" abc#d", into: view)
        #expect(view.completion?.isActive == false)
        #expect(!view.completionPanel.isVisible)
    }

    @Test func movingTheCaretAwayCloses() {
        let harness = editor()
        let view = harness.textView
        type("x [[Q1", into: view)
        #expect(view.completion?.isActive == true)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(view.completion?.isActive == false)
        #expect(!view.completionPanel.isVisible)
    }

    @Test func readOnlyViewNeverOpens() {
        let harness = editor()
        let view = harness.textView
        view.isEditable = false
        view.load("[[Q1", runs: [])
        view.setSelectedRange(NSRange(location: 4, length: 0))
        view.updateCompletion(openNew: true)
        #expect(view.completion?.isActive == false)
    }
}
