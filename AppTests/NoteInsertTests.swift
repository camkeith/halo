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
}
