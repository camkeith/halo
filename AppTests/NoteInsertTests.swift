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
        let meeting = try await rig.store.insertMeeting(title: "Budget [Q1]", createdAt: rig.notes.instant)
        let words = try await rig.store.insertDictation(
            rawText: "Ask Jon about seats.", cleanedText: nil, bundleID: nil, createdAt: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView

        let expected: [(InsertItem.Kind, String, String, String)] = [
            (.note, "n", "Reading list", "[[Reading list]]"),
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

    @Test func aMeetingLinkOpensInHaloWithoutAQuestion() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        var opened: [URL] = []
        rig.context.links.openInHalo = { opened.append($0) }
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
