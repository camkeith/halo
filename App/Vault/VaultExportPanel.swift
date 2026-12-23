import AppKit
import HaloData
import os

@MainActor final class VaultExportPanel {
    private var operation: Task<Void, Never>?

    func present(
        _ kind: VaultExportKind, in window: NSWindow, using store: LocalStore, protecting roots: [URL],
        gate: NotesWorkGate, meetingIsRecording: @escaping @MainActor @Sendable () -> Bool
    ) {
        guard operation == nil, window.isVisible, window.attachedSheet == nil else { return }
        operation = Task {
            defer { operation = nil }
            guard let selection = await confirm(kind, in: window), window.isVisible else { return }
            let picker = NSOpenPanel()
            picker.title = "Choose an Export Destination"
            picker.message = "Halo will write a folder named \(selection.folderName) in this location."
            picker.prompt = "Export"
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.allowsMultipleSelection = false
            picker.canCreateDirectories = true
            guard await picker.beginSheetModal(for: window) == .OK, let picked = picker.url else {
                return
            }

            let accessed = picked.startAccessingSecurityScopedResource()
            defer { if accessed { picked.stopAccessingSecurityScopedResource() } }

            let waitForWork: VaultExchange.Wait = { try await gate.waitForVaultWork() }
            let waitForHistory: VaultExchange.Wait = {
                try await VaultExchange.waitForHistoryReady(
                    waitForWork: waitForWork, meetingIsRecording: { await meetingIsRecording() })
            }
            let time = Date()
            let linksLeft = OSAllocatedUnfairLock(initialState: 0)
            let background = Task.detached(priority: selection.includesHistory ? .background : .utility) {
                try await VaultExchange.export(
                    selection, from: store, into: picked, protecting: roots, at: time,
                    admitExchange: { gate.workAdmission.admitExchange() },
                    reportLinksLeft: { count in linksLeft.withLock { $0 = count } },
                    waitForWork: waitForWork, waitForHistory: waitForHistory)
            }
            let progress = NSAlert()
            progress.messageText = "Exporting to \(selection.folderName)"
            progress.informativeText =
                "You can cancel before the new folder is in place. After that, Halo finishes checking the files."
            if selection.includesHistory {
                progress.informativeText += " Git history is prepared while this Mac is plugged in and idle."
            }
            let indicator = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 220, height: 16))
            indicator.isIndeterminate = true
            indicator.startAnimation(nil)
            progress.accessoryView = indicator
            progress.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            progress.beginSheetModal(for: window) { result in
                if result == .alertFirstButtonReturn { background.cancel() }
            }
            let result = await background.result
            if progress.window.sheetParent === window {
                window.endSheet(progress.window, returnCode: .stop)
            }
            await showResult(result, linksLeft: linksLeft.withLock { $0 }, in: window)
        }
    }

    /// What each export writes, in the owner's words. `VaultSurfaceTests` reads these, so the preview the owner
    /// agrees to is the one under test (O3, O6).
    static let historyCheckboxTitle = "Include history as a git repository"

    static func title(for kind: VaultExportKind) -> String {
        kind == .markdown ? "Export as Obsidian Vault" : "Export Everything"
    }

    static func scopeText(for kind: VaultExportKind) -> String {
        if kind == .markdown {
            return
                "Halo will write plaintext Markdown notes and supported attachments. Including Git history can also expose earlier text that is still retained in Halo."
        }
        return
            "Halo will write a plaintext JSONL bundle with notes, retained versions, attachments, dictionary entries, snippets, and the dictation text you see, including corrections. Canvas and Base files keep their exact bytes in inert files, and the bundle includes their original names. \(MemoryOffer.isEnabled ? "Audio, meetings, Ask chats, and memories" : "Audio, meetings, and Ask chats") stay in Halo."
    }

    static func noticeText(for kind: VaultExportKind) -> String {
        scopeText(for: kind)
            + "\n\nHalo writes temporary plaintext files in this folder. An interruption can leave hidden copies. "
            + "Spotlight, backups, and sync services can copy or index this export. "
            + "Replacing this export or deleting notes in Halo won’t erase other copies."
    }

    /// The preview sheet, and the Obsidian export's history checkbox, which starts clear (O3, O5).
    static func confirmation(for kind: VaultExportKind) -> (alert: NSAlert, history: NSButton?) {
        let alert = NSAlert()
        alert.messageText = title(for: kind)
        alert.informativeText = noticeText(for: kind)
        var history: NSButton?
        if kind == .markdown {
            let checkbox = NSButton(checkboxWithTitle: historyCheckboxTitle, target: nil, action: nil)
            checkbox.state = .off
            alert.accessoryView = checkbox
            history = checkbox
        }
        alert.addButton(withTitle: "Choose Destination…")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return (alert, history)
    }

    private func confirm(_ kind: VaultExportKind, in window: NSWindow) async -> VaultExportSelection? {
        let (alert, history) = Self.confirmation(for: kind)
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        return kind == .markdown ? .obsidian(includeHistory: history?.state == .on) : .everything
    }

    /// The sentence after an export. It counts the links whose place Halo could not rewrite, as the import's review
    /// counts its unresolved links.
    static func completionText(folder: String, linksLeft: Int) -> String {
        let done = "Your files are in \(folder)."
        switch linksLeft {
        case 0: return done
        case 1: return done + " 1 link to an exported note or attachment was left as written."
        default: return done + " \(linksLeft) links to exported notes or attachments were left as written."
        }
    }

    private func showResult(_ result: Result<URL, any Error>, linksLeft: Int, in window: NSWindow) async {
        let alert = NSAlert()
        // Cancel dismisses the progress sheet immediately. The owner may close its window
        // while an already installed export is still being verified.
        func presentResult() async -> NSApplication.ModalResponse {
            guard window.isVisible, window.attachedSheet == nil else { return alert.runModal() }
            return await alert.beginSheetModal(for: window)
        }
        switch result {
        case .success(let url):
            alert.messageText = "Export complete"
            alert.informativeText = Self.completionText(folder: url.lastPathComponent, linksLeft: linksLeft)
            alert.addButton(withTitle: "Show in Finder")
            alert.addButton(withTitle: "Done")
            if await presentResult() == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            return
        case .failure(let error):
            if error is VaultPublication.InstalledNeedsRecovery {
                alert.messageText = "Halo wrote the export but couldn’t finish checking it"
                alert.informativeText =
                    "The new plaintext folder is visible. A hidden copy of the previous export may remain. "
                    + "Choose the same location again so Halo can verify its files and finish cleanup."
            } else if error is CancellationError {
                alert.messageText = "Export canceled"
                alert.informativeText = "Halo didn’t install a new export. Earlier copies may still exist."
            } else if error is VaultRoot.PossibleRemnants {
                alert.messageText = "An earlier export may have left plaintext files"
                alert.informativeText =
                    "Halo left unverified files untouched. Show hidden files in Finder (⇧⌘.) to review entries "
                    + "starting with .halo-vault-stage-. Choose a different folder to export."
            } else if error as? VaultPathError == .unsupportedReplacement {
                alert.messageText = "This folder cannot replace an existing export"
                alert.informativeText = "Choose a different parent folder to write a fresh export."
            } else if error as? VaultPathError == .unsupportedFilesystem {
                alert.messageText = "This volume cannot hold a Halo export"
                alert.informativeText = "Choose a folder on a local APFS or Mac OS Extended volume."
            } else {
                switch error as? VaultExportError {
                case .invalidated:
                    alert.messageText = "Your library changed during export"
                    alert.informativeText = "Export again to write a fresh copy."
                case .receiptConflict:
                    alert.messageText = "Halo couldn’t verify the existing export"
                    alert.informativeText =
                        "Hidden plaintext files may remain. Choose another parent folder for a fresh export."
                case nil:
                    alert.messageText = "Export couldn’t finish"
                    alert.informativeText =
                        "Hidden plaintext files may remain. Choose the same location again so Halo can check its files."
                }
            }
        }
        alert.addButton(withTitle: "OK")
        _ = await presentResult()
    }
}
