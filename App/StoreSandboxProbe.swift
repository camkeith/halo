#if DEBUG && HALO_APP_STORE
    import AppKit
    import Darwin
    import HaloCore
    import HaloData

    /// Debug store builds only (add-macos-testflight D9): proves in the real sandbox that Markdown import and both
    /// exports work on a folder a person granted. `Scripts/store-probe.sh` opens Halo with a synthetic folder, and
    /// Launch Services grants that folder exactly as an open panel would. The library is a scratch one with keys in
    /// memory, so the probe touches neither the real library nor the keychain. The JSON holds codes and counts only.
    @MainActor enum StoreSandboxProbe {
        /// The folder Launch Services delivered, set before launch finishes.
        static var picked: URL?

        /// Runs when launched with `-HaloStoreProbe <absolute file>`; the run ends the process.
        static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloStoreProbe"), arguments.indices.contains(index + 1)
            else { return false }
            let output = URL(filePath: arguments[index + 1])
            Task {
                var result = ["loginItem": "\(LoginItem.live.status())"]
                if let picked {
                    result["aboveGrant"] = aboveGrant(picked)
                    do {
                        try await exercise(picked, into: &result)
                    } catch {
                        result["stopped"] = code(error)
                    }
                } else {
                    result["stopped"] = "noFolder"
                }
                let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                try? data?.write(to: output, options: .atomic)
                exit(0)
            }
            return true
        }

        private static func exercise(_ picked: URL, into result: inout [String: String]) async throws {
            let files = FileManager.default
            let scratch = files.temporaryDirectory.appending(path: "store-probe-\(UUID().uuidString)")
            let library = scratch.appending(path: "Library", directoryHint: .isDirectory)
            let inside = library.appending(path: "Inside", directoryHint: .isDirectory)
            try files.createDirectory(at: inside, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: scratch) }

            // The app's own storage stays refused, at its top and below it.
            for (name, folder) in [("protectedTop", library), ("protectedInside", inside)] {
                do {
                    _ = try VaultRoot(picked: folder, protecting: [library])
                    result[name] = "opened"
                } catch {
                    result[name] = code(error)
                }
            }

            let store = LocalStore(root: library, keys: MemoryKeyStore(), requiresNotesRecovery: true)
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            guard let key = try await store.pendingVaultRecoveryKey() else { throw StoreError.recoveryRequired }
            try await store.confirmVaultRecovery(key: key)
            _ = try await store.insertDictation(
                rawText: "Synthetic dictation.", cleanedText: nil, bundleID: nil, createdAt: Date())

            let imports = VaultImportCoordinator(store: store, gate: NotesWorkGate())
            await imports.prepare(
                picked: picked.appending(path: "Input", directoryHint: .isDirectory), protecting: [library])?.value
            result["review"] = "\(imports.phase)"
            await imports.start(trustingText: false, verifyRecovery: { true })?.value
            result["import"] = "\(imports.phase) notes=\(imports.progress.notes)"

            // One note, as its More menu exports it (add-small-requests D4): a file, the same file replaced, then a
            // folder once the note embeds an image.
            let note = try await store.createNote(title: "Single", body: "Synthetic.", at: Date())
            for name in ["noteFile", "noteFileAgain", "noteFolder"] {
                do {
                    var body = "Synthetic."
                    if name == "noteFolder" {
                        let image = try await store.addAttachment(
                            noteID: note, name: "Pixel.png", contentType: "image/png", data: Data("pixel".utf8),
                            taint: .thirdParty, at: Date())
                        body = "![[\(image)]]"
                        _ = try await store.commitNote(
                            id: note, title: "Single", body: body, author: .owner, runs: [], at: Date())
                    }
                    let export = try await NoteExport.make(title: "Single", text: body, noteID: note, store: store)
                    // A file goes where the save panel says; a folder goes inside the place the person picked.
                    _ = try await export.write(
                        to: export.isFolder ? picked : picked.appending(path: export.suggestedName))
                    result[name] = export.isFolder == (name == "noteFolder") ? "ok" : "wrongKind"
                } catch {
                    result[name] = code(error)
                }
            }

            // The second export of each kind replaces the first, which swaps two folders inside the grant.
            for (name, selection) in [
                ("obsidian", VaultExportSelection.obsidian(includeHistory: false)),
                ("obsidianHistory", .obsidian(includeHistory: true)), ("everything", .everything),
            ] {
                for pass in 1...2 {
                    do {
                        _ = try await VaultExchange.export(
                            selection, from: store, into: picked, protecting: [library], at: Date(), waitForWork: {},
                            waitForHistory: {})
                        result["\(name)\(pass)"] = "ok"
                    } catch {
                        result["\(name)\(pass)"] = code(error)
                    }
                }
            }
            await store.close()
        }

        /// The sandbox's answer for the folder above the grant: without a refusal here the run proves nothing.
        private static func aboveGrant(_ picked: URL) -> String {
            let fd = open(picked.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
            guard fd >= 0 else { return errno == EPERM ? "refused" : "errno\(errno)" }
            close(fd)
            return "opened"
        }

        /// The error's type and case, never its message.
        private static func code(_ error: any Error) -> String {
            "\(type(of: error)).\(String(describing: error).prefix { $0 != "(" && $0 != " " })"
        }
    }
#endif
