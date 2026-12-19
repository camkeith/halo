import AppKit
import Foundation
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

/// Export and Show in Finder… (add-small-requests D4), into a temporary folder. No panel or Finder window opens.
@Suite(.serialized) @MainActor struct NoteExportTests {
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "halo-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func aPlainNoteBecomesOneMarkdownFileWithItsLatestText() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = try await rig.store.createNote(title: "Plan: Q1/Q2", body: "# Café\r\n", at: rig.notes.instant)
        let host = try await rig.open(id)
        let view = host.editor.sourceView
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.insertText("[[Other note]] ![[Other note]]", replacementRange: view.selectedRange())

        let export = try await host.makeExport()
        #expect(export.suggestedName == "Plan- Q1-Q2.md")
        #expect(!export.isFolder)
        let panel = NoteEditorHost.exportPanel(for: export)
        #expect(!(panel is NSOpenPanel))
        #expect(panel.message == "This copy is not encrypted. Anyone who can open it can read it.")
        #expect(panel.nameFieldStringValue == "Plan- Q1-Q2.md")

        let target = folder.appending(path: export.suggestedName)
        // The save panel asks before it replaces a file, so a Replace is carried out.
        try Data("old".utf8).write(to: target)
        let file = try await export.write(to: target)
        #expect(file == target)
        #expect(try Data(contentsOf: file) == Data(view.string.utf8))
        #expect(try await rig.store.noteBody(id: id) == view.string)
    }

    @Test func aNoteWithAttachmentsBecomesANewFolderBesideWhatIsThere() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = try await rig.store.createNote(title: "Venue", body: "", at: rig.notes.instant)
        let bytes = Data("%PDF-1.7 sample".utf8)
        let name = try await rig.store.addAttachment(
            noteID: id, name: "Agreement.pdf", contentType: "application/pdf", data: bytes, taint: .thirdParty,
            at: rig.notes.instant)
        let body = "![[\(name)]] and again ![[\(name)]]"
        _ = try await rig.store.commitNote(
            id: id, title: "Venue", body: body, author: .owner, runs: [], at: rig.notes.instant.addingTimeInterval(1))
        let host = try await rig.open(id)

        let export = try await host.makeExport()
        #expect(export.attachments == [.init(name: "Agreement.pdf", data: bytes)])
        #expect(export.message.contains("its attachment. This copy is not encrypted."))
        // A folder can't be replaced, so the panel picks the place and never offers Replace.
        let panel = try #require(NoteEditorHost.exportPanel(for: export) as? NSOpenPanel)
        #expect(panel.canChooseDirectories && !panel.canChooseFiles && !panel.allowsMultipleSelection)
        #expect(panel.canCreateDirectories)
        #expect(panel.message == export.message && panel.message.contains("\u{201C}Venue\u{201D}"))

        // Finder shows the whole copy. Names already there, a file or a folder, are left alone.
        try Data("mine".utf8).write(to: folder.appending(path: "Venue 2"))
        for name in ["Venue", "Venue 3"] {
            let shown = try await export.write(to: folder)
            #expect(shown.lastPathComponent == name && shown.hasDirectoryPath)
            #expect(try String(contentsOf: shown.appending(path: "Venue.md"), encoding: .utf8) == body)
            #expect(try Data(contentsOf: shown.appending(path: "Agreement.pdf")) == bytes)
        }
        #expect(try Data(contentsOf: folder.appending(path: "Venue 2")) == Data("mine".utf8))
        await #expect(throws: NoteExport.Failure.unwritable) {
            try await export.write(to: folder.appending(path: "no such folder"))
        }
    }

    @Test(arguments: [
        ("Q1 planning", "Q1 planning"), ("../up", "-up"), ("", "Note"), (".hidden", "hidden"), ("CON", "Note"),
        ("a/b\\c", "a-b-c"),
    ])
    func titlesBecomeSafeFileNames(_ title: String, _ name: String) {
        #expect(NoteExport.fileName(for: title) == name)
    }

    @Test func theMenusOfferExportOnlyOverTheEditor() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Plan", body: "Text", at: rig.notes.instant)
        let host = try await rig.open(id)
        let file = try #require(MainMenu.make(registry: LibraryFixtures.registry).items.first { $0.title == "File" })
        let item = try #require(file.submenu?.items.first { $0.title == NoteExport.title })
        #expect(rig.controller.validateMenuItem(item))
        #expect(host.contextMenuItems().contains { $0.action == item.action })
        await host.openAsOf(rig.notes.instant.addingTimeInterval(60))
        #expect(!rig.controller.validateMenuItem(item))
    }
}
