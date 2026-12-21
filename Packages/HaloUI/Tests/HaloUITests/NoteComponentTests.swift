import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// The component catalog and its surfaces (add-notes-live-editing D2).
@Suite(.serialized) @MainActor struct NoteComponentTests {
    private func editor(_ text: String = "") -> EditorHarness {
        let harness = EditorHarness(text: text)
        harness.textView.completionSource = CompletionSource(notes: { [NoteCandidate(title: "Target")] })
        return harness
    }

    private func type(_ text: String, into view: HaloTextView) {
        for character in text {
            view.insertText(String(character), replacementRange: view.selectedRange())
        }
    }

    // MARK: The catalog

    @Test func catalogOrderAndTitles() {
        #expect(
            NoteComponent.allCases.map(\.rawValue) == [
                "bodyText", "heading1", "heading2", "heading3", "bulletedList", "numberedList", "checklist", "quote",
                "callout", "codeBlock", "table", "divider", "link", "noteLink", "imageOrPDF", "date", "todaysDate",
                "currentTime",
            ])
        #expect(NoteComponent.groups.flatMap { $0 } == NoteComponent.allCases)
        #expect(NoteComponent.table.title == "Table" && NoteComponent.table.menuTitle == "Table\u{2026}")
        #expect(NoteComponent.noteLink.menuTitle == "Note Link\u{2026}")
        #expect(NoteComponent.divider.menuTitle == "Divider")
        #expect(NoteComponent.imageOrPDF.plainTitle == "Image or PDF")
        #expect(NoteComponent.date.help == "Links to that day's daily note")
        #expect(NoteComponent.todaysDate.help == "Types today's date as text")
        for component in NoteComponent.allCases {
            #expect(NSImage(systemSymbolName: component.symbol, accessibilityDescription: nil) != nil, "\(component)")
        }
        #expect(
            NoteComponent.allCases.filter { $0.kind == .inline } == [
                .link, .noteLink, .date, .todaysDate, .currentTime,
            ])
        #expect(
            NoteComponent.allCases.compactMap(\.chooser) == [
                .calloutType, .codeLanguage, .tableSize, .link, .noteLink, .file, .date,
            ])
        #expect(NoteComponent.table.chord == NoteShortcuts.table)
    }

    @Test func whereEachComponentCanGo() {
        let plain: [NoteComponent] = [.todaysDate, .currentTime]
        let inline: [NoteComponent] = [.link, .noteLink, .date, .todaysDate, .currentTime]
        #expect(NoteComponent.allCases.filter { $0.isAvailable(in: .body) } == NoteComponent.allCases)
        #expect(NoteComponent.allCases.filter { $0.isAvailable(in: .table) } == inline)
        #expect(NoteComponent.allCases.filter { $0.isAvailable(in: .frontMatter) } == plain)
        #expect(NoteComponent.allCases.filter { $0.isAvailable(in: .codeBlock) } == plain)
    }

    // MARK: Every surface lists the catalog

    /// The component ids of a surface's rows with its named extras removed; any other row fails the test.
    private func ids(_ items: [NSMenuItem], surface: NoteComponent.Surface) -> [String] {
        let extras = Set(NoteComponent.surfaceExtras(surface).map { NoteComponent.itemIdentifier($0) })
        var ids: [String] = []
        for item in items where !item.isSeparatorItem {
            guard let identifier = item.identifier else {
                Issue.record("row without an identifier: \(item.title)")
                continue
            }
            if extras.contains(identifier) { continue }
            guard identifier.rawValue.hasPrefix("note.component.") else {
                Issue.record("unexpected row \(identifier.rawValue)")
                continue
            }
            ids.append(String(identifier.rawValue.dropFirst("note.component.".count)))
        }
        return ids
    }

    /// The Insert menu's items as `App/MainMenu.swift` builds them: the catalog, then the two moved items.
    static func insertMenuItems() -> [NSMenuItem] {
        var items = NoteComponent.menuItems(placement: .atCaret, target: nil, bindsChords: true)
        items.append(.separator())
        for extra in NoteComponent.surfaceExtras(.insertMenu) {
            let item = NSMenuItem(title: extra.rawValue, action: nil, keyEquivalent: "")
            item.identifier = NoteComponent.itemIdentifier(extra)
            items.append(item)
        }
        return items
    }

    @Test func everySurfaceListsTheCatalog() async throws {
        let catalog = NoteComponent.allCases.map(\.rawValue)
        // "/": the rows the popover shows for an empty query.
        let harness = editor()
        let view = harness.textView
        type("/", into: view)
        let rows = try #require(view.completion?.rows)
        var slash: [String] = []
        for row in rows {
            guard case .command(let command) = row.kind else {
                Issue.record("unexpected row \(row.title)")
                continue
            }
            switch command {
            case .component(let component): slash.append(component.rawValue)
            case .insertTemplate:
                #expect(NoteComponent.surfaceExtras(.slash) == [.insertTemplate])
            }
        }
        #expect(slash == catalog)
        #expect(rows.last?.kind == .command(.insertTemplate))
        // The Insert menu, the block "+" and the context menu's Insert submenu.
        #expect(ids(Self.insertMenuItems(), surface: .insertMenu) == catalog)
        #expect(ids(view.blockPlusMenu().items, surface: .blockPlus) == catalog)
        let context = try #require(view.componentMenuItems().first { $0.title == "Insert" }?.submenu)
        #expect(ids(context.items, surface: .contextMenu) == catalog)
        // The plus picker's Blocks rows.
        let picker = InsertPickerModel { _, _ in [] }
        await picker.reload()
        let blocks = try #require(picker.sections.first { $0.title == InsertPickerModel.blocksTitle })
        #expect(blocks.items.map { $0.component?.rawValue ?? "unexpected \($0.title)" } == catalog)
        #expect(NoteComponent.surfaceExtras(.plusPicker).isEmpty)
        // Titles differ by surface, ids do not.
        #expect(
            Self.insertMenuItems().first { $0.identifier == NoteComponent.table.itemIdentifier }?.title
                == "Table\u{2026}")
        #expect(rows.first { $0.kind == .command(.component(.table)) }?.title == "Table")
    }

    @Test func insertMenuBindsOnlyItsOwnChord() {
        let items = Self.insertMenuItems().filter { !$0.keyEquivalent.isEmpty }
        #expect(items.map(\.identifier) == [NoteComponent.table.itemIdentifier])
        #expect(items.first?.keyEquivalent == "t")
        #expect(items.first?.keyEquivalentModifierMask == [.option, .command])
    }

    // MARK: Inserting

    /// The spec's "Slash command with a chooser": Escape leaves the exact bytes, the caret after `/tab` and no Undo;
    /// a commit replaces `/tab` with the table as one Undo named "Insert Table".
    @Test func slashChooserCancelRestores() throws {
        let harness = editor("Plans\n\n")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        var pending: [(ComponentChoice?) -> Void] = []
        var opened: [NoteComponent.Chooser] = []
        view.presentChooser = { chooser, _, done in
            opened.append(chooser)
            pending.append(done)
        }
        view.setSelectedRange(NSRange(location: 7, length: 0))
        type("/tab", into: view)
        harness.endEvent()
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(opened == [.tableSize])
        #expect(view.string == "Plans\n\n/tab")
        try #require(pending.count == 1)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        pending.removeFirst()(nil)
        harness.endEvent()
        #expect(view.string == "Plans\n\n/tab")
        #expect(view.selectedRange() == NSRange(location: 11, length: 0))
        #expect(undo.undoActionName != "Insert Table")
        // Again, and this time a size is chosen.
        view.updateCompletion(openNew: true)
        #expect(view.completion?.rows.first?.title == "Table")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try #require(pending.count == 1)
        pending.removeFirst()(.table(columns: 2, rows: 1))
        harness.endEvent()
        #expect(view.string == "Plans\n\n| Column 1 | Column 2 |\n| --- | --- |\n|  |  |\n\n")
        #expect(view.selectedRange() == NSRange(location: 47, length: 0))
        #expect(undo.undoActionName == "Insert Table")
        undo.undo()
        #expect(view.string == "Plans\n\n/tab")
    }

    /// A change to the note while a chooser is open cancels it: nothing is written.
    @Test func aWriteWhileTheChooserIsOpenCancelsIt() {
        let harness = editor("Plans")
        let view = harness.textView
        var pending: ((ComponentChoice?) -> Void)?
        view.presentChooser = { _, _, done in pending = done }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.table)
        view.reload("Plans and more", runs: [])
        pending?(.table(columns: 2, rows: 1))
        #expect(view.string == "Plans and more")
    }

    /// A block component from a caret surface scrolls its caret into view and is announced once.
    @Test func blockInsertScrollsAndAnnounces() throws {
        let nested = (1...80).map { "  - item \($0)" }.joined(separator: "\n")
        let harness = editor("- a\n" + nested + "\n- b")
        let view = harness.textView
        let undo = try #require(view.undoManager)
        var heard: [String] = []
        view.announce = { heard.append($0) }
        view.presentChooser = { _, _, done in done(.table(columns: 2, rows: 1)) }
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.scrollRangeToVisible(NSRange(location: 0, length: 0))
        view.insertComponent(.table)
        harness.endEvent()
        let caret = view.selectedRange()
        let text = view.string as NSString
        #expect(
            text.substring(to: caret.location).hasSuffix("  - item 80\n\n| Column 1 | Column 2 |\n| --- | --- |\n| "))
        #expect(text.hasSuffix("|  |  |\n\n- b"))
        #expect(heard == ["Table inserted"])
        #expect(undo.undoActionName == "Insert Table")
        let screen = view.firstRect(forCharacterRange: caret, actualRange: nil)
        let rect = view.convert(view.window?.convertFromScreen(screen) ?? .zero, from: nil)
        #expect(view.visibleRect.minY > 0)
        #expect(view.visibleRect.intersects(rect))
    }

    @Test func blockComponentsAreOffInATableRow() {
        let harness = editor("Intro\n\n| a | b |\n| --- | --- |\n| 1 | 2 |")
        let view = harness.textView
        view.setSelectedRange(NSRange(location: 33, length: 0))
        #expect(!view.canInsert(.table))
        #expect(!view.canInsert(.divider))
        #expect(view.canInsert(.todaysDate))
        #expect(view.canInsert(.noteLink))
        // A selection from the paragraph into the table counts as in the table.
        view.setSelectedRange(NSRange(location: 1, length: 30))
        #expect(!view.canInsert(.table))
        // The "+" still places after its block.
        #expect(view.canInsert(.divider, placement: .after(block: NSRange(location: 7, length: 30))))
        view.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(view.canInsert(.table))
        view.readingRenderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: UserDefaults(suiteName: "NoteComponentTests")!),
            actions: ReadingActions(openNote: { _ in }, toggleTask: { _ in }, links: .inert))
        #expect(!view.canInsert(.todaysDate))
    }

    @Test func onlyPlainTextInFrontMatterAndCode() {
        let harness = editor("---\ntags: a\n---\n\n```\ncode\n```")
        let view = harness.textView
        for offset in [5, 22] {
            view.setSelectedRange(NSRange(location: offset, length: 0))
            #expect(
                NoteComponent.allCases.filter { view.canInsert($0) } == [.todaysDate, .currentTime], "\(offset)")
        }
    }

    /// An inline item writes `\|` for each `|` in a table row, so the row keeps its cell count.
    @Test func inlineTextInATableRowEscapesPipes() {
        let harness = editor("| a | b |\n| --- | --- |\n| 1 |  |")
        let view = harness.textView
        view.presentChooser = { _, _, done in done(.text("[[Roadmap|the plan]]")) }
        view.setSelectedRange(NSRange(location: 30, length: 0))
        view.insertComponent(.noteLink)
        #expect(view.string == "| a | b |\n| --- | --- |\n| 1 | [[Roadmap\\|the plan]] |")
        #expect(view.undoManager?.undoActionName == "Insert Note Link")
        let table = HaloMarkdown.parse(view.string).blocks.first
        #expect(table?.kind == .table)
        #expect(HaloMarkdown.parse(view.string).links.map(\.target) == ["Roadmap"])
    }

    /// From the "+" beside a code block an inline item goes on a new body line after it, the block unchanged.
    @Test func inlineItemFromThePlusBesideCode() {
        let text = "```\ncode\n```\n\nAfter"
        let harness = editor(text)
        let view = harness.textView
        view.presentChooser = { _, _, done in done(.text("[[Target]]")) }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.noteLink, placement: .after(block: NSRange(location: 0, length: 13)))
        #expect(view.string == "```\ncode\n```\n\n[[Target]]\n\nAfter")
        view.insertComponent(.todaysDate, placement: .after(block: NSRange(location: 0, length: 13)))
        #expect(view.string.hasPrefix("```\ncode\n```\n\n"))
        #expect(HaloMarkdown.parse(view.string).blocks.first?.kind == .codeBlock(fenced: true))
    }

    /// Image or PDF… asks the App with its placement; nothing is written until the App writes the embed.
    @Test func imageOrPDFAsksTheApp() {
        let harness = editor("Plans")
        let view = harness.textView
        var asked: [ComponentPlacement] = []
        view.onChooseAttachment = { asked.append($0) }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertComponent(.imageOrPDF)
        #expect(asked == [.atCaret])
        #expect(view.string == "Plans")
        var heard: [String] = []
        view.announce = { heard.append($0) }
        view.writeComponent(.imageOrPDF, choice: .embed(name: "chart.pdf", isPDF: true), placement: .atCaret)
        #expect(view.string == "Plans\n\n![[chart.pdf]]\n\n")
        #expect(heard == ["PDF inserted"])
    }

    @Test func menuItemsCarryTheirRequest() throws {
        let harness = editor("Plans")
        let view = harness.textView
        let items = NoteComponent.menuItems(placement: .atCaret, target: view)
        let divider = try #require(items.first { $0.identifier == NoteComponent.divider.itemIdentifier })
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertNoteComponent(divider)
        #expect(view.string == "Plans\n\n---\n\n")
        #expect(view.selectedRange() == NSRange(location: 12, length: 0))
    }

    /// The Insert menu's items validate against the caret's region and say why they are off (design D2).
    @Test func insertItemsSayWhyTheyAreOff() {
        for (text, caret, place) in [
            ("| a | b |\n| - | - |\n| 1 | 2 |", 22, "table"), ("```\ncode\n```", 5, "code block"),
            ("---\ntitle: x\n---\n\nPlans", 6, "properties"),
        ] {
            let harness = EditorHarness(text: text)
            defer { harness.window.close() }
            let view = harness.textView
            view.setSelectedRange(NSRange(location: caret, length: 0))
            for item in NoteComponent.menuItems(placement: .atCaret, target: nil) where !item.isSeparatorItem {
                let component = (item.representedObject as? NoteComponentRequest)?.component
                let on = view.validateUserInterfaceItem(item)
                #expect(on == component?.isAvailable(in: BlockEdits.region(in: text, selection: view.selectedRange())))
                if on {
                    #expect(item.toolTip == component?.help)
                    #expect(item.accessibilityHelp() == nil)
                } else {
                    #expect(
                        item.toolTip
                            == "Move out of the \(place) to add this. The + beside the \(place) adds it after the \(place)."
                    )
                    #expect(item.accessibilityHelp() == "Move out of the \(place) to add this.")
                }
            }
        }
    }

    /// Where no "+" lists the item (Insert › Template…, Format › Link…), the tooltip is the first sentence only
    /// (mutant O3).
    @Test func helpWithoutThePlus() {
        for (region, place) in [
            (BlockEdits.Region.table, "table"), (.codeBlock, "code block"), (.frontMatter, "properties"),
        ] {
            let help = NoteComponent.unavailableHelp(in: region, plusListsIt: false)
            #expect(help?.tooltip == "Move out of the \(place) to add this.")
            #expect(help?.accessibility == help?.tooltip)
        }
        #expect(NoteComponent.unavailableHelp(in: .body, plusListsIt: false) == nil)
    }
}
