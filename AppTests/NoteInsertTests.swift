import AppKit
import Foundation
import HaloCore
import HaloData
import HaloNotes
import HaloUI
import Testing

@testable import Halo

/// The note's plus button over the live window and a temporary library (add-small-requests D3).
@Suite(.serialized) @MainActor struct NoteInsertTests {
    @Test func eachKindInsertsAtTheCaretAsOneUndo() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Plan", body: "Start  end", at: rig.notes.instant)
        let list = try await rig.store.createNote(title: "Reading list", body: "Books", at: rig.notes.instant)
        let meeting = try await rig.store.insertMeeting(title: "Budget [Q1]", createdAt: rig.notes.instant)
        let words = try await rig.store.insertDictation(
            rawText: "Ask Jon about seats.", cleanedText: nil, bundleID: nil, createdAt: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView

        let expected: [(InsertItem.Kind, String, String, String)] = [
            (.note, list, "Reading list", "[[Reading list]]"),
            (.meeting, meeting, "Budget [Q1]", "[Budget \\[Q1\\]](halo://meeting/\(meeting))"),
            (.dictation, words, "Ask Jon", "Ask Jon about seats."),
        ]
        for (kind, itemID, title, inserted) in expected {
            view.setSelectedRange(NSRange(location: 6, length: 0))
            host.showInsert()
            #expect(host.insertPicker != nil)
            await host.insert(InsertItem(kind: kind, itemID: itemID, title: title, detail: ""))
            #expect(host.insertPicker == nil)
            #expect(view.string == "Start \(inserted) end")
            // Only the meeting's title can come from outside Halo.
            #expect(view.taintRuns.isEmpty == (kind != .meeting))
            rig.undo.undo()
            #expect(view.string == "Start  end")
        }
    }

    /// A link's title is text too: it carries the label of the note it came from, read when it is inserted.
    @Test func aNoteLinkCarriesTheNotesLabel() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        try await rig.store.beginVaultImport(sourceID: "vault", at: at)
        for (id, trusted) in [("outside", false), ("trusted", true)] {
            try await rig.store.importVaultNote(
                VaultImportNote(
                    sourceID: "vault", entryID: id, noteID: id, title: "Plan \(id)", body: "Seats", folders: [],
                    clipping: false, trustedText: trusted, occurrences: []), at: at)
        }
        let own = try await rig.store.createNote(title: "Own", body: "Mine", at: at)
        let pasted = try await rig.store.createNote(title: "Pasted", body: "", at: at)
        _ = try await rig.store.commitNote(
            id: pasted, title: "Pasted", body: "Theirs, mine", author: .owner,
            runs: [TaintRun(start: 0, end: 6, label: .thirdParty)], at: at)
        let host = try await rig.open(try await rig.store.createNote(title: "Into", body: "", at: at))
        let view = host.editor.sourceView
        let expected = [
            ("outside", "Plan outside", true), ("trusted", "Plan trusted", true), (own, "Own", false),
            (pasted, "Pasted", true), ("no such note", "Gone", true),
        ]
        for (id, title, isThirdParty) in expected {
            view.selectAll(nil)
            await host.insert(InsertItem(kind: .note, itemID: id, title: title, detail: ""))
            let whole = EditorTaintRun(start: 0, end: view.string.utf16.count, label: .thirdParty)
            #expect(!view.string.isEmpty)
            #expect(view.taintRuns == (isThirdParty ? [whole] : []), "\(id)")
        }
    }

    /// No title ends its link early or leads to another note.
    @Test(arguments: [
        "a]] [x](https://example.com) [[b", "a|b", "a#b", "a\nb", "a#^b", "[a]", "`a` <b> *c*", "a\\", "a/b [c]",
        "a.md", "![[a]]", "", "Meeting notes",
    ])
    func anyTitleLeadsBackToItsNote(_ title: String) async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        // The note a cut-short title would lead to.
        _ = try await rig.store.createNote(title: "a", body: "", at: at)
        let target = try await rig.store.createNote(title: title, body: "Text", at: at)
        let into = try await rig.store.createNote(title: "Into", body: "Start  end `code`", at: at)
        let host = try await rig.open(into)
        var opened: [String] = []
        rig.context.openNote = { opened.append($0) }
        rig.context.links.openInHalo = {
            opened.append($0.lastPathComponent)
            return true
        }
        rig.context.links.openInBrowser = { opened.append($0.absoluteString) }
        let view = host.editor.sourceView
        view.setSelectedRange(NSRange(location: 6, length: 0))
        await host.insert(InsertItem(kind: .note, itemID: target, title: title, detail: ""))
        let links = HaloMarkdown.parse(view.string).links
        #expect(links.count == 1)
        let link = try #require(links.first)
        #expect(link.range == NSRange(location: 6, length: view.string.utf16.count - "Start  end `code`".utf16.count))
        await host.follow(link)?.value
        #expect(opened == [target])
        let written = (view.string as NSString).substring(with: link.range)
        if ["a\nb", "Meeting notes"].contains(title) { #expect(written.hasPrefix("[[")) }
    }

    /// What stands beside the caret never turns the link into an embed or plain text.
    @Test(arguments: ["Wow!", "a\\", "!", "see [", "a!\\", "Plain "], [InsertItem.Kind.note, .meeting])
    func theTextBesideTheCaretLeavesTheLinkALink(_ before: String, _ kind: InsertItem.Kind) async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        let target =
            kind == .note
            ? try await rig.store.createNote(title: "Reading list", body: "Books", at: at)
            : try await rig.store.insertMeeting(title: "Reading list", createdAt: at)
        let body = "First\n\(before)(then) end"
        let host = try await rig.open(try await rig.store.createNote(title: "Into", body: body, at: at))
        let view = host.editor.sourceView
        let caret = "First\n\(before)".utf16.count
        view.setSelectedRange(NSRange(location: caret, length: 0))
        await host.insert(InsertItem(kind: kind, itemID: target, title: "Reading list", detail: ""))
        let links = HaloMarkdown.parse(view.string).links
        let link = try #require(links.first)
        #expect(links.count == 1 && link.kind == .link, "\(view.string)")
        #expect((view.string as NSString).substring(to: caret) == "First\n\(before)")
        let written = (view.string as NSString).substring(with: link.range)
        #expect(
            written == (kind == .note ? "[[Reading list]]" : "[Reading list](\(LocalStore.meetingLink(target)))"))
        if kind == .meeting {
            #expect(
                view.taintRuns == [
                    EditorTaintRun(start: link.range.location, end: NSMaxRange(link.range), label: .thirdParty)
                ])
        }
        rig.undo.undo()
        #expect(view.string == body)
    }

    /// In code nothing is a link, so nothing is added to make one.
    @Test func aLinkInCodeIsInsertedAsItIs() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        let list = try await rig.store.createNote(title: "Reading list", body: "Books", at: at)
        let host = try await rig.open(try await rig.store.createNote(title: "Into", body: "```\n!\n```", at: at))
        host.editor.sourceView.setSelectedRange(NSRange(location: 5, length: 0))
        await host.insert(InsertItem(kind: .note, itemID: list, title: "Reading list", detail: ""))
        #expect(host.editor.sourceView.string == "```\n![[Reading list]]\n```")
    }

    @Test func thePickerOffersRelatedThenRecentAndNeverTheNoteItself() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        let id = try await rig.store.createNote(title: "Northwind budget", body: "", at: at)
        let related = try await rig.store.createNote(title: "Northwind call", body: "Seats", at: at)
        let recent = try await rig.store.createNote(title: "Groceries", body: "Milk", at: at)
        let meeting = try await rig.store.insertMeeting(title: "Design weekly", createdAt: at)
        let source = NoteInsertSource(
            store: rig.store, noteID: id, title: "Northwind budget", calendar: .current, now: at)

        let all = await source.sections(query: "", kinds: Set(InsertItem.Kind.allCases))
        #expect(all.first?.title == NoteInsertSource.related)
        #expect(all.first?.items.map(\.itemID) == [related])
        #expect(Set(all.last?.items.map(\.itemID) ?? []) == [recent, meeting])

        let meetings = await source.sections(query: "", kinds: [.meeting])
        #expect(meetings.flatMap(\.items).map(\.itemID) == [meeting])
        let found = await source.sections(query: "milk", kinds: [.note])
        #expect(found.flatMap(\.items).map(\.itemID) == [recent])
    }

    /// A `halo:` link that names no note or meeting says so. One that names one opens it and says nothing.
    @Test(arguments: ["halo://settings", "halo://meeting/not-an-id", "halo:note", "HALO://people/1", "meeting", "note"])
    func aHaloLinkOpensOrSaysItCannot(_ link: String) async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        var said: [String] = []
        rig.context.links.openInHalo = { rig.model.openHaloLink($0) }
        rig.context.links.say = { said.append($0) }
        let item = UUID().uuidString.lowercased()
        let target =
            switch link {
            case "meeting": LocalStore.meetingLink(item)
            case "note": LocalStore.noteLink(item)
            default: link
            }
        let id = try await rig.store.createNote(title: "Plan", body: "[Open](\(target))", at: rig.notes.instant)
        let host = try await rig.open(id)
        await host.follow(try #require(HaloMarkdown.parse(host.editor.sourceView.string).links.first))?.value
        if link == target {
            #expect(said == ["Halo can't open \(link). It doesn't lead to a note or a meeting."])
            #expect(rig.model.state.path == [.item(.note, id)])
        } else {
            #expect(said.isEmpty)
            #expect(rig.model.state.path.last == .item(link == "meeting" ? .meeting : .note, item))
        }
    }

    @Test func aMeetingLinkOpensInHaloWithoutAQuestion() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        var opened: [URL] = []
        rig.context.links.openInHalo = {
            opened.append($0)
            return true
        }
        let link = LocalStore.meetingLink(UUID().uuidString)
        let id = try await rig.store.createNote(title: "Plan", body: "[Budget](\(link))", at: rig.notes.instant)
        let host = try await rig.open(id)
        let target = try #require(HaloMarkdown.parse(host.editor.sourceView.string).links.first)
        await host.follow(target)?.value
        #expect(opened.map(\.absoluteString) == [link])
    }

    @Test func insertIsOffWhileHistoryCoversTheNote() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Plan", body: "Text", at: rig.notes.instant)
        let host = try await rig.open(id)
        let item = NSMenuItem(
            title: "", action: #selector(MainWindowController.insertInNote(_:)), keyEquivalent: "")
        #expect(rig.controller.validateMenuItem(item))
        await host.openAsOf(rig.notes.instant.addingTimeInterval(60))
        #expect(!rig.controller.validateMenuItem(item))
        host.showInsert()
        #expect(host.insertPicker == nil)
    }

    // MARK: Image or PDF… (add-notes-live-editing D2)

    private static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jE7kAAAAASUVORK5CYII=")!

    /// `chart.png` in a new temporary folder.
    private static func chartFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "chart.png")
        try png.write(to: url)
        return url
    }

    /// A file panel that answers when the test says, so edits can happen while it is open.
    @MainActor private final class Panel {
        var done: (@MainActor (URL?) -> Void)?
        var opened = 0
    }

    private func heldPanel(_ rig: NoteViewRig) -> Panel {
        let panel = Panel()
        rig.context.chooseFile = { _, done in
            panel.opened += 1
            panel.done = done
        }
        return panel
    }

    @Test func imageFromTheInsertMenuAtTheEndOfAParagraph() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let url = try Self.chartFile()
        rig.context.chooseFile = { _, done in done(url) }
        let id = try await rig.store.createNote(title: "A", body: "Done", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 4, length: 0))
        let item = try #require(NoteMenuTests.insertItem(.imageOrPDF))
        #expect(view.validateUserInterfaceItem(item))
        #expect(NoteMenuTests.send(item, in: rig.controller.window))
        await rig.context.paste.attachments.pending?.value
        #expect(view.string == "Done\n\n![[chart.png]]\n\n")
        #expect(view.taintRuns == [EditorTaintRun(start: 6, end: 20, label: .thirdParty)])
        #expect(rig.undo.undoActionName == "Insert Image or PDF")
        #expect(try await rig.store.attachmentData(name: "chart.png")?.data == Self.png)
        rig.undo.undo()
        #expect(view.string == "Done")
        #expect(view.taintRuns.isEmpty)
    }

    /// The "+" beside a block that is not the caret's, with typing elsewhere while the file is stored.
    @Test func imageFromThePlusWhileTypingElsewhere() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let url = try Self.chartFile()
        let panel = heldPanel(rig)
        let id = try await rig.store.createNote(title: "A", body: "Plans\n\nNext", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 11, length: 0))
        view.insertComponent(.imageOrPDF, placement: .after(block: BlockEdits.plusBlock(in: view.string, at: 0)))
        #expect(panel.opened == 1)
        for character in " Call Jon" { view.insertText(String(character), replacementRange: view.selectedRange()) }
        panel.done?(url)
        await rig.context.paste.attachments.pending?.value
        #expect(view.string == "Plans\n\n![[chart.png]]\n\n\n\nNext Call Jon")
        #expect(view.selectedRange().location == (view.string as NSString).length)
    }

    /// One pass of the main run loop. `run(until:)` may not be called from an async function itself.
    private static func passRunLoop() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }

    /// The spec's "Image from a slash command", and a cancelled panel that changes nothing.
    @Test(arguments: [true, false])
    func imageFromSlash(chooses: Bool) async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let url = try Self.chartFile()
        rig.context.chooseFile = { _, done in done(chooses ? url : nil) }
        let id = try await rig.store.createNote(title: "A", body: "Plans\n\n", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        rig.controller.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 7, length: 0))
        for character in "/image" { view.insertText(String(character), replacementRange: view.selectedRange()) }
        // Return is a later event than the typing, and only the run loop closes the typing's undo group, so the
        // test drives one pass here as the app does between two keystrokes (product audit 4). The embed that lands
        // inside the typing's own pass is `EmbedPlacementTests.slashImageInTheTypingsPass`.
        Self.passRunLoop()
        let typed = view.string
        let before = rig.undo.undoActionName
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await rig.context.paste.attachments.pending?.value
        if chooses {
            #expect(!view.string.contains("/image"))
            #expect(view.string.hasPrefix("Plans\n\n![[chart.png]]"))
            #expect(rig.undo.undoActionName == "Insert Image or PDF")
            rig.undo.undo()
            #expect(view.string == typed)
        } else {
            #expect(view.string == typed)
            #expect(view.selectedRange() == NSRange(location: 13, length: 0))
            #expect(rig.undo.undoActionName == before)
        }
    }

    /// The spec's "Halo write over the place": the note as the write left it, no Undo, the file discarded and the
    /// caption asking to choose it again.
    @Test func haloWriteOverThePlace() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let url = try Self.chartFile()
        let panel = heldPanel(rig)
        let id = try await rig.store.createNote(title: "A", body: "Intro\n\nPlans\n\nNext", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        view.insertComponent(.imageOrPDF, placement: .after(block: BlockEdits.plusBlock(in: view.string, at: 7)))
        view.reload("Intro\n\nNext", runs: [])
        panel.done?(url)
        let attachments = rig.context.paste.attachments
        await attachments.pending?.value
        #expect(view.string == "Intro\n\nNext")
        #expect(rig.undo.undoActionName != "Insert Image or PDF")
        #expect(attachments.caption == NoteAttachments.placementRefusal)
        #expect(try await rig.store.attachmentData(name: "chart.png") == nil)
    }

    /// Insert › Template… from mid-line: the expansion goes after the paragraph with blank lines around it (not
    /// inside the sentence), at the place followed through a Halo write while the sheet was open, as one Undo
    /// "Insert Template" with the template's runs (slice 1 audits).
    @Test func templateGoesWhereABlockGoes() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        let template = try await rig.store.createNote(
            title: "Agenda", body: "## {{title}}\n\n- Jon\n", runs: [TaintRun(start: 0, end: 2, label: .thirdParty)],
            isTemplate: true, at: at)
        let host = try await rig.open(try await rig.store.createNote(title: "Q3", body: "Plans for Q3\n\nNext", at: at))
        let view = host.editor.sourceView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let placement = view.embedPlacement(for: .atCaret)
        view.reload("Cameron\n\nPlans for Q3\n\nNext", runs: [])
        await host.insertTemplate(template, at: placement)
        #expect(view.string == "Cameron\n\nPlans for Q3\n\n## Q3\n\n- Jon\n\n\n\nNext")
        #expect(view.selectedRange() == NSRange(location: 37, length: 0))
        #expect(view.taintRuns == [EditorTaintRun(start: 23, end: 25, label: .thirdParty)])
        #expect(rig.undo.undoActionName == NoteInspectorCopy.insertTemplate)
        rig.undo.undo()
        #expect(view.string == "Cameron\n\nPlans for Q3\n\nNext")
    }

    /// A template whose place an edit removed, or that was deleted while the sheet was open, adds nothing and says
    /// so under the editor, as a chosen file does (round 2 run audit B5).
    @Test func aRefusedTemplateSaysSo() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        let template = try await rig.store.createNote(
            title: "Agenda", body: "## {{title}}\n", isTemplate: true, at: at)
        let host = try await rig.open(
            try await rig.store.createNote(title: "Q3", body: "Intro\n\nPlans\n\nNext", at: at))
        let view = host.editor.sourceView
        let attachments = rig.context.paste.attachments
        let placement = view.embedPlacement(for: .after(block: BlockEdits.plusBlock(in: view.string, at: 7)))
        view.reload("Intro\n\nNext", runs: [])
        await host.insertTemplate(template, at: placement)
        #expect(view.string == "Intro\n\nNext")
        #expect(rig.undo.undoActionName != NoteInspectorCopy.insertTemplate)
        #expect(attachments.caption == NoteAttachments.templatePlacementRefusal)
        attachments.dismissCaption()

        view.setSelectedRange(NSRange(location: 2, length: 0))
        let missing = view.embedPlacement(for: .atCaret)
        await host.insertTemplate("no-such-template", at: missing)
        #expect(view.string == "Intro\n\nNext")
        #expect(attachments.caption == NoteAttachments.templateMissingRefusal)
    }

    /// A dictation inserted into a table row stays in that row: its line break becomes a space and its `|` is stored
    /// as `\|`, so the rows below stay a table (slice 1 audits).
    @Test func dictationInATableRowStaysInTheRow() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        let words = try await rig.store.insertDictation(
            rawText: "one\ntwo | three", cleanedText: nil, bundleID: nil, createdAt: at)
        let body = "| A | B |\n| --- | --- |\n| x | y |\n| z | w |"
        let host = try await rig.open(try await rig.store.createNote(title: "Into", body: body, at: at))
        let view = host.editor.sourceView
        view.setSelectedRange(NSRange(location: 27, length: 0))
        host.showInsert()
        #expect(host.insertPicker?.blockRegion == .table)
        await host.insert(InsertItem(kind: .dictation, itemID: words, title: "one", detail: ""))
        #expect(view.string == "| A | B |\n| --- | --- |\n| xone two \\| three | y |\n| z | w |")
    }

    /// A Recent row in a table row stores `\|`, so the row keeps its cells; in front matter the rows are off.
    @Test func libraryRowsWhereTheCaretIs() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = rig.notes.instant
        let target = try await rig.store.createNote(title: "A|B", body: "", at: at)
        let body = "| a | b |\n| - | - |\n| 1 | 2 |"
        let host = try await rig.open(try await rig.store.createNote(title: "Into", body: body, at: at))
        let view = host.editor.sourceView
        view.setSelectedRange(NSRange(location: 22, length: 0))
        host.showInsert()
        #expect(host.insertPicker?.blockRegion == .table)
        await host.insert(InsertItem(kind: .note, itemID: target, title: "A|B", detail: ""))
        let row = try #require(view.string.components(separatedBy: "\n").last)
        #expect(row.contains("A\\|B"))
        #expect(row.replacingOccurrences(of: "\\|", with: "").filter { $0 == "|" }.count == 3)

        let other = try await rig.open(
            try await rig.store.createNote(title: "Props", body: "---\ntitle: x\n---\n\nNext", at: at))
        other.editor.sourceView.setSelectedRange(NSRange(location: 6, length: 0))
        other.showInsert()
        let picker = try #require(other.insertPicker)
        #expect(!picker.isEnabled(InsertItem(kind: .note, itemID: target, title: "A|B", detail: "")))
        #expect(!picker.canChooseFile)
    }
}
