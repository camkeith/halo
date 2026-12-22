import AppKit
import Testing

@testable import HaloUI

/// The Format menu's commands (design D11): each wraps or unwraps Markdown as one Undo and is
/// enabled only in an editable note.
@Suite(.serialized) @MainActor struct FormatCommandTests {
    private func check(
        _ marker: String, _ action: (HaloTextView) -> Void, _ selector: Selector
    ) throws {
        let harness = EditorHarness(text: "a word here")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 2, length: 4))
        action(view)
        harness.endEvent()
        #expect(view.string == "a \(marker)word\(marker) here")
        #expect(view.selectedRange() == NSRange(location: 2 + marker.count, length: 4))
        action(view)
        harness.endEvent()
        #expect(view.string == "a word here")
        undo.undo()
        #expect(view.string == "a \(marker)word\(marker) here")
        undo.undo()
        #expect(view.string == "a word here")
        #expect(view.validateUserInterfaceItem(NSMenuItem(title: "", action: selector, keyEquivalent: "")))
        view.isEditable = false
        #expect(!view.validateUserInterfaceItem(NSMenuItem(title: "", action: selector, keyEquivalent: "")))
    }

    @Test func bold() throws {
        try check("**", { $0.formatBold(nil) }, #selector(HaloTextView.formatBold(_:)))
    }

    @Test func italic() throws {
        try check("*", { $0.formatItalic(nil) }, #selector(HaloTextView.formatItalic(_:)))
    }

    @Test func strikethrough() throws {
        try check("~~", { $0.formatStrikethrough(nil) }, #selector(HaloTextView.formatStrikethrough(_:)))
    }

    @Test func highlight() throws {
        try check("==", { $0.formatHighlight(nil) }, #selector(HaloTextView.formatHighlight(_:)))
    }

    @Test func inlineCode() throws {
        try check("`", { $0.formatInlineCode(nil) }, #selector(HaloTextView.formatInlineCode(_:)))
    }

    @Test func wordAtTheCaretAndSelectedMarkers() {
        let harness = EditorHarness(text: "a word here")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 4, length: 0))
        view.formatBold(nil)
        #expect(view.string == "a **word** here")
        view.formatItalic(nil)
        #expect(view.string == "a ***word*** here")
        view.formatBold(nil)
        #expect(view.string == "a *word* here")
        view.setSelectedRange(NSRange(location: 2, length: 6))
        view.formatItalic(nil)
        #expect(view.string == "a word here")
        #expect(view.selectedRange() == NSRange(location: 2, length: 4))
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.formatBold(nil)
        #expect(view.string == "**a** word here")
        #expect(view.selectedRange() == NSRange(location: 2, length: 1))
        view.load("a , b", runs: [])
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.formatBold(nil)
        #expect(view.string == "a ****, b")
        #expect(view.selectedRange() == NSRange(location: 4, length: 0))
    }

    @Test func wrappingKeepsProvenance() {
        let harness = EditorHarness(text: "", runs: [])
        let view = harness.textView
        view.load("a word here", runs: [EditorTaintRun(start: 2, end: 6, label: .thirdParty)])
        view.setSelectedRange(NSRange(location: 2, length: 4))
        view.formatBold(nil)
        #expect(view.taintRuns == [EditorTaintRun(start: 4, end: 8, label: .thirdParty)])
    }

    @Test func headings() throws {
        let harness = EditorHarness(text: "Para\n# Title\n")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.formatHeading2(nil)
        harness.endEvent()
        #expect(view.string == "## Para\n# Title\n")
        #expect(view.selectedRange() == NSRange(location: 5, length: 0))
        view.setSelectedRange(NSRange(location: 10, length: 0))
        view.formatHeading2(nil)
        harness.endEvent()
        #expect(view.string == "## Para\n## Title\n")
        view.formatHeading2(nil)
        harness.endEvent()
        #expect(view.string == "## Para\nTitle\n")
        undo.undo()
        #expect(view.string == "## Para\n## Title\n")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.formatHeading1(nil)
        view.formatHeading3(nil)
        #expect(view.string.hasPrefix("### Para\n"))
    }

    @Test func checklist() throws {
        let harness = EditorHarness(text: "Buy milk\n- item\n  nested")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.formatChecklist(nil)
        harness.endEvent()
        #expect(view.string == "- [ ] Buy milk\n- item\n  nested")
        view.setSelectedRange(NSRange(location: 17, length: 0))
        view.formatChecklist(nil)
        harness.endEvent()
        #expect(view.string == "- [ ] Buy milk\n- [ ] item\n  nested")
        view.setSelectedRange(NSRange(location: 30, length: 0))
        view.formatChecklist(nil)
        harness.endEvent()
        #expect(view.string == "- [ ] Buy milk\n- [ ] item\n  - [ ] nested")
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.formatChecklist(nil)
        harness.endEvent()
        // The first item leaves the list as a removal, so a blank line separates the paragraph (design D3).
        #expect(view.string == "Buy milk\n\n- [ ] item\n  - [ ] nested")
        undo.undo()
        #expect(view.string == "- [ ] Buy milk\n- [ ] item\n  - [ ] nested")
    }

    /// Format's block items (add-notes-live-editing D3): each rewrites only markers as one Undo named for it.
    @Test(arguments: [
        ("Plans", #selector(HaloTextView.formatBulletedList(_:)), "- Plans", "Bulleted List"),
        ("Plans", #selector(HaloTextView.formatNumberedList(_:)), "1. Plans", "Numbered List"),
        ("Plans", #selector(HaloTextView.formatQuote(_:)), "> Plans", "Quote"),
        ("- Plans", #selector(HaloTextView.formatBodyText(_:)), "Plans", "Body Text"),
        ("> Plans", #selector(HaloTextView.formatBodyText(_:)), "Plans", "Body Text"),
        ("Plans", #selector(HaloTextView.formatHeading2(_:)), "## Plans", "Heading 2"),
    ])
    func blockItems(_ before: String, _ action: Selector, _ after: String, _ name: String) throws {
        let harness = EditorHarness(text: before)
        let view = harness.textView
        let undo = try #require(view.undoManager)
        view.setSelectedRange(NSRange(location: (before as NSString).length, length: 0))
        #expect(view.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: "")))
        view.perform(action, with: nil)
        harness.endEvent()
        #expect(view.string == after)
        #expect(undo.undoActionName == name)
        undo.undo()
        #expect(view.string == before)
    }

    /// Callout and Code Block ask their type or language first; cancelling changes nothing.
    @Test func calloutAndCodeBlockAsk() throws {
        let harness = EditorHarness(text: "Plans\n\nShip it")
        let view = harness.textView
        var asked: [NoteComponent.Chooser] = []
        var pending: ((ComponentChoice?) -> Void)?
        view.presentChooser = { chooser, _, done in
            asked.append(chooser)
            pending = done
        }
        view.setSelectedRange(NSRange(location: 0, length: 14))
        view.formatCallout(nil)
        pending?(nil)
        #expect(view.string == "Plans\n\nShip it")
        #expect(view.undoManager?.canUndo == false)
        view.formatCallout(nil)
        pending?(.callout(type: "tip"))
        #expect(view.string == "> [!tip]\n> Plans\n>\n> Ship it")
        #expect(view.undoManager?.undoActionName == "Callout")
        // Callout in a callout's body asks again and changes its type; Body Text removes it.
        view.setSelectedRange(NSRange(location: 20, length: 0))
        view.formatCallout(nil)
        pending?(.callout(type: "note"))
        #expect(asked == [.calloutType, .calloutType, .calloutType])
        #expect(view.string == "> [!note]\n> Plans\n>\n> Ship it")
        view.setSelectedRange(NSRange(location: 0, length: (view.string as NSString).length))
        view.formatBodyText(nil)
        #expect(view.string == "Plans\n\nShip it")
        view.load("let x = 1", runs: [])
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.formatCodeBlock(nil)
        pending?(.codeBlock(language: "swift"))
        #expect(view.string == "```swift\nlet x = 1\n```")
        #expect(asked.last == .codeLanguage)
        view.setSelectedRange(NSRange(location: 12, length: 0))
        view.formatCodeBlock(nil)
        #expect(view.string == "let x = 1")
        #expect(asked.count == 4)
    }

    @Test func indentAndOutdent() throws {
        let harness = EditorHarness(text: "- a\n- b")
        let view = harness.textView
        var beeps = 0
        view.beepHook = { beeps += 1 }
        view.setSelectedRange(NSRange(location: 7, length: 0))
        view.formatIndent(nil)
        harness.endEvent()
        #expect(view.string == "- a\n  - b")
        #expect(view.undoManager?.undoActionName == "Indent")
        view.formatOutdent(nil)
        harness.endEvent()
        #expect(view.string == "- a\n- b")
        #expect(view.undoManager?.undoActionName == "Outdent")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let undoable = view.undoManager?.canUndo
        view.formatIndent(nil)
        view.formatOutdent(nil)
        #expect(view.string == "- a\n- b")
        #expect(beeps == 2)
        #expect(view.undoManager?.canUndo == undoable)
    }

    /// Block items are off in front matter and tables, on in a code block (Body Text removes its fences).
    @Test func blockItemsWhereTheyAct() {
        let text = "---\ntitle: x\n---\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n```\ncode\n```\n"
        let harness = EditorHarness(text: text)
        let view = harness.textView
        let quote = NSMenuItem(title: "", action: #selector(HaloTextView.formatQuote(_:)), keyEquivalent: "")
        for (offset, enabled) in [(6, false), (24, false), (55, true)] {
            view.setSelectedRange(NSRange(location: offset, length: 0))
            #expect(view.validateUserInterfaceItem(quote) == enabled, "\(offset)")
        }
        view.setSelectedRange(NSRange(location: 24, length: 0))
        view.formatHeading1(nil)
        view.formatQuote(nil)
        #expect(view.string == text)
        view.setSelectedRange(NSRange(location: 55, length: 0))
        view.formatBodyText(nil)
        #expect(view.string == "---\ntitle: x\n---\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\ncode\n")
    }

    /// A fence with a blank line in it is one block: Format › Code Block on any of its lines makes the whole fence
    /// body text, without asking for a language, and loses no code line (slice 1 run audit).
    @Test func codeBlockOnAFenceWithABlankLine() {
        let text = "```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter"
        for offset in [9, 19, 20] {
            let harness = EditorHarness(text: text)
            let view = harness.textView
            var asked = false
            view.presentChooser = { _, _, done in
                asked = true
                done(nil)
            }
            view.setSelectedRange(NSRange(location: offset, length: 0))
            view.formatCodeBlock(nil)
            #expect(!asked, "\(offset)")
            #expect(view.string == "let a = 1\n\nlet b = 2\n\nAfter", "\(offset)")
            harness.endEvent()
            view.undoManager?.undo()
            #expect(view.string == text, "\(offset)")
        }
    }

    /// Format's block items and Turn Into are off in a raw HTML block and change nothing there.
    @Test func blockItemsAreOffInRawHTML() {
        let text = "<div>\nhtml block\n</div>\n\nAfter"
        let harness = EditorHarness(text: text)
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 8, length: 0))
        for (_, action) in HaloTextView.turnIntoItems {
            #expect(!view.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: "")))
        }
        view.formatHeading1(nil)
        view.formatQuote(nil)
        #expect(view.string == text)
        view.setSelectedRange(NSRange(location: 26, length: 0))
        let heading = NSMenuItem(title: "", action: #selector(HaloTextView.formatHeading1(_:)), keyEquivalent: "")
        #expect(view.validateUserInterfaceItem(heading))
    }

    /// Format's block items and Turn Into that cannot act say why in their help; where they act the help is empty.
    @Test func blockItemsSayWhyTheyAreOff() {
        let text = "---\ntitle: x\n---\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n<div>\nhtml\n</div>\n\nPlans"
        let harness = EditorHarness(text: text)
        let view = harness.textView
        let quote = NSMenuItem(title: "", action: #selector(HaloTextView.formatQuote(_:)), keyEquivalent: "")
        for (offset, why) in [
            (6, "Move out of the properties to change this block."),
            (24, "Move out of the table to change this block."),
            (57, "Halo keeps HTML as you wrote it, so it doesn't change this block."),
            (text.utf16.count, nil),
        ] as [(Int, String?)] {
            view.setSelectedRange(NSRange(location: offset, length: 0))
            #expect(view.validateUserInterfaceItem(quote) == (why == nil), "\(offset)")
            #expect(quote.toolTip == why, "\(offset)")
            #expect(quote.accessibilityHelp() == why, "\(offset)")
        }
        // Code inside a quote, callout or list, and HTML that runs past a blank line or sits in a quote, say why too.
        let nestedCode = "Halo keeps code in a quote, callout or list as you wrote it, so it doesn't change this block."
        let html = "Halo keeps HTML as you wrote it, so it doesn't change this block."
        let tab = "Halo keeps lines indented with a tab as you wrote them, so it doesn't change this block."
        let inner =
            "Halo keeps the lines under an item in a quote or list as you wrote them, so it doesn't change this block."
        for (note, offset, why) in [
            ("> ```\n> x\n> ```\n\nAfter", 8, nestedCode),
            ("> [!tip]\n> ```\n> a\n> ```\n\nAfter", 2, nestedCode),
            ("> - ```\n>   x\n>   ```\n\nAfter", 11, nestedCode),
            ("<pre>\na\n\nb\n</pre>\n\nAfter", 9, html),
            ("> <pre>\n> a\n>\n> b\n> </pre>\n\nAfter", 20, html),
            ("- a\n  \tmore\n\nAfter", 2, tab),
            ("> - a\n>\n>   more\n\nAfter", 4, inner),
            ("- - a\n\n    more\n\nAfter", 4, inner),
        ] {
            let other = EditorHarness(text: note)
            other.textView.setSelectedRange(NSRange(location: offset, length: 0))
            #expect(!other.textView.validateUserInterfaceItem(quote), "\(note)")
            #expect(quote.toolTip == why, "\(note)")
            // Heading 1 sent anyway (a key equivalent) leaves the note as it was.
            other.textView.formatHeading1(nil)
            #expect(other.textView.string == note, "\(note)")
        }
        // Link… with a selection in the properties says why too.
        let link = NSMenuItem(title: "", action: #selector(HaloTextView.formatLink(_:)), keyEquivalent: "")
        view.setSelectedRange(NSRange(location: 4, length: 5))
        #expect(!view.validateUserInterfaceItem(link))
        #expect(link.toolTip == "Move out of the properties to add this.")
    }

    /// A kind that would make the lines below read as code is off with its reason, while the kinds that keep the list
    /// stay on, and the answers follow the caret and the text.
    @Test func aKindSaysWhyItIsOffForTheLinesBelow() {
        let text = "- a\n    - b\n    - c\n\nPlans"
        let harness = EditorHarness(text: text)
        let view = harness.textView
        func off() -> [String] {
            HaloTextView.turnIntoItems.compactMap { component, action in
                let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
                let on = view.validateUserInterfaceItem(item)
                #expect(on == (item.toolTip == nil))
                #expect(item.accessibilityHelp() == item.toolTip)
                if let why = item.toolTip {
                    #expect(
                        why == "The lines below would read differently after this change. "
                            + "Outdent them first.")
                }
                return on ? nil : component.menuTitle
            }
        }
        view.setSelectedRange(NSRange(location: 10, length: 0))
        #expect(off() == ["Heading 1", "Heading 2", "Heading 3", "Quote", "Callout\u{2026}", "Code Block\u{2026}"])
        // The chord sent anyway changes nothing.
        view.formatHeading1(nil)
        #expect(view.string == text)
        view.setSelectedRange(NSRange(location: 25, length: 0))
        #expect(off().isEmpty)
        view.setSelectedRange(NSRange(location: 18, length: 0))
        view.formatOutdent(nil)
        #expect(view.string == "- a\n    - b\n- c\n\nPlans")
        view.setSelectedRange(NSRange(location: 10, length: 0))
        #expect(off().isEmpty)
        view.formatHeading1(nil)
        #expect(view.string == "- a\n# b\n- c\n\nPlans")
    }

    /// On an empty line a block item writes the kind's marker there, as in 0.0.2, as one Undo named for it.
    @Test func blockItemsActOnAnEmptyLine() throws {
        let cases: [(note: String, caret: Int, action: Selector, after: String, caretAfter: Int, name: String)] = [
            ("", 0, #selector(HaloTextView.formatHeading1(_:)), "# ", 2, "Heading 1"),
            ("", 0, #selector(HaloTextView.formatChecklist(_:)), "- [ ] ", 6, "Checklist"),
            ("Intro\n\n", 7, #selector(HaloTextView.formatHeading1(_:)), "Intro\n\n# ", 9, "Heading 1"),
            ("Intro\n\nNext", 6, #selector(HaloTextView.formatHeading2(_:)), "Intro\n\n## \n\nNext", 10, "Heading 2"),
            (
                "Intro\n\nNext", 6, #selector(HaloTextView.formatChecklist(_:)), "Intro\n\n- [ ] \n\nNext", 13,
                "Checklist"
            ),
            ("- a\n", 4, #selector(HaloTextView.formatChecklist(_:)), "- a\n- [ ] ", 10, "Checklist"),
            ("Intro\n- ", 8, #selector(HaloTextView.formatChecklist(_:)), "Intro\n- [ ] ", 12, "Checklist"),
            ("Intro\n\n", 7, #selector(HaloTextView.formatQuote(_:)), "Intro\n\n> \n\n", 9, "Quote"),
            ("> ", 2, #selector(HaloTextView.formatBodyText(_:)), "", 0, "Body Text"),
        ]
        for (note, caret, action, after, caretAfter, name) in cases {
            let harness = EditorHarness(text: note)
            let view = harness.textView
            let undo = try #require(view.undoManager)
            view.setSelectedRange(NSRange(location: caret, length: 0))
            #expect(view.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: "")), "\(name)")
            view.perform(action, with: nil)
            harness.endEvent()
            #expect(view.string == after, "\(name) in \(note.debugDescription)")
            #expect(view.selectedRange() == NSRange(location: caretAfter, length: 0), "\(name)")
            #expect(undo.undoActionName == name)
            undo.undo()
            #expect(view.string == note, "\(name)")
        }
    }

    /// In the Reading view Insert, Format and Turn Into say to switch to Source.
    @Test func readingSaysToSwitchToSource() {
        let harness = EditorHarness(text: "Plans")
        let view = harness.textView
        view.isEditable = false
        view.readingRenderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: UserDefaults(suiteName: "FormatCommandTests.reading") ?? .standard),
            actions: .inert)
        let quote = NSMenuItem(title: "", action: #selector(HaloTextView.formatQuote(_:)), keyEquivalent: "")
        #expect(!view.validateUserInterfaceItem(quote))
        #expect(quote.toolTip == "Switch to Source to change this.")
        let divider = NoteComponent.menuItems(placement: .atCaret, target: view).first {
            ($0.representedObject as? NoteComponentRequest)?.component == .divider
        }
        if let divider {
            #expect(!view.validateUserInterfaceItem(divider))
            #expect(divider.toolTip == "Switch to Source to add this.")
        } else {
            Issue.record("no Divider item")
        }
    }

    private func item(_ action: Selector) -> NSMenuItem { NSMenuItem(title: "", action: action, keyEquivalent: "") }

    private static let everyFormatAction = HaloTextView.formatActions.union([
        #selector(HaloTextView.formatLink(_:)), #selector(HaloTextView.editLink(_:)),
    ])

    /// While an input method composes, every Insert and Format item is off and says why (design D4, round 2 run
    /// audit B4); after the commit they act again and the reason is gone.
    @Test func formatItemsAreOffWhileComposing() {
        // The caret is in a link, so Edit Link… would act but for the composition.
        let harness = EditorHarness(text: "Plans [ab](https://example.com)")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 8, length: 0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        var on: [String] = []
        for action in Self.everyFormatAction {
            let menuItem = item(action)
            if view.validateUserInterfaceItem(menuItem) { on.append(NSStringFromSelector(action)) }
            #expect(menuItem.toolTip == HaloTextView.finishComposingFirst, "\(action)")
            #expect(menuItem.accessibilityHelp() == HaloTextView.finishComposingFirst, "\(action)")
        }
        for menuItem in NoteComponent.menuItems(placement: .atCaret, target: view)
        where menuItem.representedObject is NoteComponentRequest {
            if view.validateUserInterfaceItem(menuItem) { on.append("insert \(menuItem.title)") }
            #expect(menuItem.toolTip == HaloTextView.finishComposingFirst, "\(menuItem.title)")
        }
        #expect(on.isEmpty, "on while composing: \(on.sorted())")
        view.unmarkText()
        for action in [#selector(HaloTextView.formatBold(_:)), #selector(HaloTextView.formatIndent(_:))] {
            let menuItem = item(action)
            #expect(view.validateUserInterfaceItem(menuItem), "\(action)")
            #expect(menuItem.toolTip == nil, "\(action)")
        }
    }

    /// Every disabled Insert and Format item says why, in Reading and in Source (round 2 product B2, run B4).
    @Test func everyDisabledFormatItemSaysWhy() {
        var silent: [String] = []
        let reading = EditorHarness(text: "Plans **bold** [a](https://example.com)")
        let view = reading.textView
        view.isEditable = false
        view.readingRenderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: UserDefaults(suiteName: "FormatCommandTests.reading") ?? .standard),
            actions: .inert)
        view.setSelectedRange(NSRange(location: 0, length: 5))
        for action in Self.everyFormatAction {
            let menuItem = item(action)
            if !view.validateUserInterfaceItem(menuItem), (menuItem.toolTip ?? "").isEmpty {
                silent.append("reading \(NSStringFromSelector(action))")
            }
        }
        let source = EditorHarness(text: "Plans")
        source.textView.setSelectedRange(NSRange(location: 2, length: 0))
        for action in Self.everyFormatAction {
            let menuItem = item(action)
            if !source.textView.validateUserInterfaceItem(menuItem), (menuItem.toolTip ?? "").isEmpty {
                silent.append("source \(NSStringFromSelector(action))")
            }
        }
        #expect(silent.isEmpty, "disabled with no help: \(silent.sorted())")

        // The exact reasons.
        let link = item(#selector(HaloTextView.formatLink(_:)))
        let edit = item(#selector(HaloTextView.editLink(_:)))
        #expect(!source.textView.validateUserInterfaceItem(link))
        #expect(link.toolTip == HaloTextView.selectWordsToLink)
        #expect(link.accessibilityHelp() == "Select the words to link.")
        #expect(!source.textView.validateUserInterfaceItem(edit))
        #expect(edit.toolTip == "Put the caret in a link to edit it.")
        let bold = item(#selector(HaloTextView.formatBold(_:)))
        let indent = item(#selector(HaloTextView.formatIndent(_:)))
        #expect(!view.validateUserInterfaceItem(bold))
        #expect(bold.toolTip == HaloTextView.switchToSourceToChange)
        #expect(!view.validateUserInterfaceItem(indent))
        #expect(indent.accessibilityHelp() == HaloTextView.switchToSourceToChange)
        #expect(!view.validateUserInterfaceItem(edit))
        #expect(edit.toolTip == HaloTextView.switchToSourceToChange)
        #expect(!view.validateUserInterfaceItem(link))
        #expect(link.toolTip == HaloTextView.switchToSourceToAdd)
        // Where they act, the reason is gone.
        source.textView.setSelectedRange(NSRange(location: 0, length: 5))
        #expect(source.textView.validateUserInterfaceItem(link))
        #expect(link.toolTip == nil)
        let linked = EditorHarness(text: "[a](https://example.com)")
        linked.textView.setSelectedRange(NSRange(location: 1, length: 0))
        #expect(linked.textView.validateUserInterfaceItem(edit))
        #expect(edit.toolTip == nil)
    }

    /// ⌘K with a selection where a link cannot go reaches the menu (the palette) rather than doing nothing.
    @Test func commandKFallsThroughWhereALinkCannotGo() throws {
        let harness = EditorHarness(text: "```\ncode\n```\n\nPlans")
        let view = harness.textView
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, characters: "k",
                charactersIgnoringModifiers: "k",
                isARepeat: false, keyCode: 40))
        var asked = 0
        view.presentChooser = { _, _, done in
            asked += 1
            done(nil)
        }
        view.setSelectedRange(NSRange(location: 4, length: 4))
        // Not taken by the editor, so the menu's palette item gets it.
        #expect(!view.performKeyEquivalent(with: event))
        #expect(asked == 0)
        view.setSelectedRange(NSRange(location: 16, length: 5))
        #expect(view.performKeyEquivalent(with: event))
        #expect(asked == 1)
    }

    @Test func disabledInTheReadingView() {
        let harness = EditorHarness(text: "word")
        let view = harness.textView
        view.isEditable = false
        for action in HaloTextView.formatActions {
            #expect(!view.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: "")))
        }
        view.setSelectedRange(NSRange(location: 0, length: 4))
        view.formatBold(nil)
        #expect(view.string == "word")
    }
}
