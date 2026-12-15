import AppKit
import Foundation
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Review round 1 of add-notes-editor: an editor never saves over text or a title it did not show (D15), and a
/// paste proof copied off the pasteboard fits only the text Halo wrote (D8).
@Suite @MainActor struct NoteStaleSaveTests {
    /// Two sessions over one note (an older view left behind): the older one's save is refused, never written over
    /// the newer text.
    @Test func anOlderSessionNeverSavesOverNewerText() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "A", body: "Start", at: rig.instant)
        let older = NoteSession(noteID: id, view: rig.editor(), store: rig.store, clock: rig.clock)
        try await older.load()
        let newer = NoteSession(noteID: id, view: rig.editor(), store: rig.store, clock: rig.clock)
        try await newer.load()

        newer.view.setSelectedRange(NSRange(location: 5, length: 0))
        type(" and a paragraph", in: newer.view)
        #expect(await newer.flush())
        older.view.setSelectedRange(NSRange(location: 5, length: 0))
        type("!", in: older.view)
        #expect(await older.flush() == false)
        #expect(older.hasPendingEdits)
        #expect(try await rig.body(id) == "Start and a paragraph")
    }

    /// A rename the session did not make (its text unchanged) moves the note's version and title: the next save
    /// lands on top of it and keeps the new title.
    @Test func aSaveKeepsARenameItDidNotMake() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Plan", body: "Text", at: rig.instant)
        let session = try await rig.open(id)
        let record = try #require(try await rig.store.noteRecord(id: id))
        try await rig.store.commitNotes(
            [NoteEdit(id: id, expectedVersionID: record.versionID, title: "Plan B", body: record.body)],
            messageKey: "renamed-note", refs: .note(id: id), author: .owner, at: rig.instant)

        session.view.setSelectedRange(NSRange(location: 4, length: 0))
        type(" more", in: session.view)
        #expect(await session.flush())
        let saved = try #require(try await rig.store.noteRecord(id: id))
        #expect(saved.title == "Plan B")
        #expect(saved.body == "Text more")
    }

    /// The dictated marker of Copy Last Transcript, reused by another app on its own text, reads as from outside
    /// Halo; on the exact copied text it still reads as the owner's own words.
    @Test func aDictatedMarkerOnOtherTextIsForeign() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let general = NSPasteboard(name: NSPasteboard.Name("NoteStaleSaveTests.\(UUID().uuidString)"))
        defer { general.releaseGlobally() }
        let writer = PasteboardWriter(pasteboard: general, sourceBundleID: "io.github.camkeith.halo.dev")
        guard case .written = writer.writePlain("call the bank", markers: false, dictated: true) else {
            Issue.record("the copy was not written")
            return
        }
        let marker = try #require(general.string(forType: DictationPasteMarker.type))
        let view = rig.editor()
        let provider = NotePasteSupport(settings: rig.settings, attachments: attachments(rig))
        defer { withExtendedLifetime(provider) {} }
        view.pasteboardProvider = provider

        view.readPaste(from: general, matchStyle: false)
        #expect(view.string == "call the bank")
        #expect(view.taintRuns.isEmpty)

        let reused = FakeNotePasteboard()
        reused.strings = [.string: " wire the money", DictationPasteMarker.type: marker]
        view.readPaste(from: reused, matchStyle: false)
        #expect(view.string == "call the bank wire the money")
        #expect(view.taintRuns == [EditorTaintRun(start: 13, end: 28, label: .thirdParty)])
    }

    /// A taint-runs payload copied from a note fits only its text and runs: on other text, or with its runs
    /// emptied to claim the text as the owner's, the paste reads as from outside Halo.
    @Test func aTaintProofOnOtherTextOrRunsIsForeign() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let provider = NotePasteSupport(settings: rig.settings, attachments: attachments(rig))
        defer { withExtendedLifetime(provider) {} }
        let source = rig.editor()
        source.pasteboardProvider = provider
        source.load("Own pasted", runs: [EditorTaintRun(start: 4, end: 10, label: .thirdParty)])
        source.setSelectedRange(NSRange(location: 0, length: 10))
        let copy = NSPasteboard(name: NSPasteboard.Name("NoteStaleSaveTests.\(UUID().uuidString)"))
        defer { copy.releaseGlobally() }
        #expect(source.writeSelection(to: copy, types: source.writablePasteboardTypes))
        let data = try #require(copy.data(forType: NotePaste.taintRunsType))

        let target = rig.editor()
        target.pasteboardProvider = provider
        target.readPaste(from: copy, matchStyle: false)
        #expect(target.string == "Own pasted")
        #expect(target.taintRuns == [EditorTaintRun(start: 4, end: 10, label: .thirdParty)])

        let otherText = FakeNotePasteboard()
        otherText.strings = [.string: "Different words"]
        otherText.datas = [NotePaste.taintRunsType: data]
        let first = rig.editor()
        first.pasteboardProvider = provider
        first.readPaste(from: otherText, matchStyle: false)
        #expect(first.taintRuns == [EditorTaintRun(start: 0, end: 15, label: .thirdParty)])

        var payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload["runs"] = [Any]()
        let stripped = FakeNotePasteboard()
        stripped.strings = [.string: "Own pasted"]
        stripped.datas = [NotePaste.taintRunsType: try JSONSerialization.data(withJSONObject: payload)]
        let second = rig.editor()
        second.pasteboardProvider = provider
        second.readPaste(from: stripped, matchStyle: false)
        #expect(second.taintRuns == [EditorTaintRun(start: 0, end: 10, label: .thirdParty)])
    }

    private func attachments(_ rig: NotesRig) -> NoteAttachments {
        NoteAttachments(store: rig.store, noteID: { _ in nil }, now: { rig.instant })
    }
}
