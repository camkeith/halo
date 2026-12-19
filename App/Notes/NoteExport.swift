import AppKit
import HaloCore
import HaloData
import HaloNotes
import HaloUI

/// One note as a readable copy outside the encrypted library (add-small-requests D4): a Markdown file, or a folder
/// with that file and the images and PDFs the note embeds. The text is the note's, byte for byte.
nonisolated struct NoteExport: Sendable {
    struct Attachment: Equatable, Sendable {
        var name: String
        var data: Data
    }

    enum Failure: Error, Equatable {
        case unsaved, unreadable, unwritable

        var sentence: String {
            switch self {
            case .unsaved: "Halo couldn't save your last changes, so it didn't export the note."
            case .unreadable: "Halo couldn't read an image or PDF in this note, so it didn't export the note."
            case .unwritable: "Halo couldn't write the copy there. Choose another place."
            }
        }
    }

    static let title = "Export and Show in Finder\u{2026}"
    static let failureTitle = "The note wasn't exported"

    /// The note's title as a file name, without an extension.
    let name: String
    let text: String
    let attachments: [Attachment]

    var isFolder: Bool { !attachments.isEmpty }
    var fileName: String { name + ".md" }
    /// What the save panel suggests, or the new folder's first choice.
    var suggestedName: String { isFolder ? name : fileName }

    /// The panel's message, read before anything is written.
    var message: String {
        let place =
            isFolder
            ? "Halo makes a new folder for \u{201C}\(name)\u{201D} in this location, with the note and its \(attachments.count == 1 ? "attachment" : "\(attachments.count) attachments"). "
            : ""
        return place + "This copy is not encrypted. Anyone who can open it can read it."
    }

    /// The note's title without what a file name cannot hold.
    static func fileName(for title: String) -> String {
        let cleaned = String(
            title.map { character in
                "/\\:<>\"|?*".contains(character) || character.isNewline ? "-" : character
            }
        ).trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        var name = ""
        for character in cleaned where name.utf8.count + String(character).utf8.count <= 200 { name.append(character) }
        return VaultNameAllocator.isPortable(name + ".md") ? name : "Note"
    }

    /// Reads the images and PDFs `text` embeds. An embedded note stays a link, as it is in the text.
    @concurrent static func make(title: String, text: String, noteID: String, store: LocalStore) async throws
        -> NoteExport
    {
        let name = fileName(for: title)
        guard let reviewed = try await store.vaultReviewedLinks(noteID: noteID, matching: text) else {
            throw Failure.unsaved
        }
        var names = VaultNameAllocator()
        _ = names.allocate(name + ".md", id: UUID())
        var seen: Set<String> = []
        var attachments: [Attachment] = []
        for link in HaloMarkdown.parse(text).links where link.kind == .embed {
            let found: (key: String, name: String, data: Data)?
            switch reviewed.occurrences[link.range] {
            case .attachment(let id, let name, _):
                guard let data = try await store.vaultNativeAttachmentBytes(id: id) else { throw Failure.unreadable }
                found = (id, name, data)
            case .note, .unresolved:
                found = nil
            case nil:
                guard !reviewed.isImported, let key = link.targetKey,
                    let content = try await store.attachmentData(name: link.target)
                else { continue }
                found = (key, content.name, content.data)
            }
            guard let found, seen.insert(found.key).inserted else { continue }
            attachments.append(Attachment(name: names.allocate(found.name, id: UUID()), data: found.data))
        }
        return NoteExport(name: name, text: text, attachments: attachments)
    }

    /// Writes the copy and returns what Finder selects. A plain note goes to `url`, where the save panel has already
    /// asked about replacing a file. A note with attachments becomes a new folder inside `url`, named like it or with
    /// the next free number, because a copy of it is the folder: moving only the Markdown file would lose the rest.
    @concurrent func write(to url: URL) async throws -> URL {
        guard isFolder else {
            do { try Data(text.utf8).write(to: url, options: .atomic) } catch { throw Failure.unwritable }
            return url
        }
        let folder = try makeFolder(in: url)
        do {
            for file in [Attachment(name: fileName, data: Data(text.utf8))] + attachments {
                try file.data.write(
                    to: folder.appending(path: file.name, directoryHint: .notDirectory), options: .withoutOverwriting)
            }
        } catch {
            // Only the folder this call just made.
            try? FileManager.default.removeItem(at: folder)
            throw Failure.unwritable
        }
        return folder
    }

    private func makeFolder(in place: URL) throws(Failure) -> URL {
        for number in 1...999 {
            let name = number == 1 ? name : "\(name) \(number)"
            // No trailing slash: with one, a file of this name reads as a missing folder.
            let path = place.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
            if mkdir(path, 0o755) == 0 { return place.appending(path: name, directoryHint: .isDirectory) }
            guard errno == EEXIST else { break }
        }
        throw .unwritable
    }
}

extension NoteEditorHost {
    /// The note has its editor on screen, so its commands can act.
    var canExport: Bool { isLoaded && diff == nil && asOf == nil }

    /// The note's copy, after its pending text is saved.
    func makeExport() async throws -> NoteExport {
        guard let session, await session.flush() else { throw NoteExport.Failure.unsaved }
        return try await NoteExport.make(
            title: storedTitle, text: editor.sourceView.string, noteID: noteID, store: store)
    }

    /// A plain note's save panel, or the place for a note's new folder: a save panel would offer to replace a folder.
    static func exportPanel(for export: NoteExport) -> NSSavePanel {
        let panel: NSSavePanel
        if export.isFolder {
            let picker = NSOpenPanel()
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.allowsMultipleSelection = false
            panel = picker
        } else {
            panel = NSSavePanel()
            panel.nameFieldStringValue = export.suggestedName
            panel.isExtensionHidden = false
        }
        panel.title = NoteExport.title
        panel.message = export.message
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        return panel
    }

    /// Export and Show in Finder…: the panel, the copy, then Finder with the copy selected.
    func exportAndShow() async {
        guard canExport, let window = editor.window else { return }
        do {
            let export = try await makeExport()
            let panel = Self.exportPanel(for: export)
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let copy = try await export.write(to: url)
            HaloLog.notes.notice("notes export ok=1 attachments=\(export.attachments.count, privacy: .public)")
            NSWorkspace.shared.activateFileViewerSelecting([copy])
        } catch {
            let failure = error as? NoteExport.Failure ?? .unreadable
            HaloLog.notes.notice("notes export ok=0 reason=\(String(describing: failure), privacy: .public)")
            let alert = NSAlert()
            alert.messageText = NoteExport.failureTitle
            alert.informativeText = failure.sentence
            await alert.beginSheetModal(for: window)
        }
    }
}
