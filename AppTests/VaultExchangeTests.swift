import Darwin
import Foundation
import HaloCore
import HaloData
import Synchronization
import Testing

@testable import Halo

@Suite struct VaultExchangeTests {
    @Test(arguments: [false, true])
    func stagingRechecksAdmissionAfterWaiting(cancel: Bool) async throws {
        try await withVault { selected, library, _ in
            let root = try VaultRoot(picked: selected, protecting: [library])
            let stage = try root.makeStaging()
            let attempts = Mutex(0)
            let destination = selected.appending(path: stage.name).appending(path: "Test.md")
            do {
                try await VaultWorkTrace.$exportAdmission.withValue({
                    attempts.withLock { count in
                        count += 1
                        return count == 1 ? nil : .now
                    }
                }) {
                    try await VaultSnapshotWriter.stageFile(
                        .init(path: "Test.md", bytes: Data([42])), into: stage.root,
                        waitForWork: {
                            guard attempts.withLock({ $0 }) == 1 else { return }
                            #expect(try Data(contentsOf: destination).isEmpty)
                            if cancel { throw CancellationError() }
                        })
                }
                #expect(!cancel)
                #expect(try Data(contentsOf: destination) == Data([42]))
            } catch is CancellationError {
                #expect(cancel)
                #expect(try Data(contentsOf: destination).isEmpty)
            }
            #expect(attempts.withLock { $0 } == (cancel ? 1 : 2))
        }
    }

    #if DEBUG
        @Test func everythingIncludesSettledJournalAndExcludesUnsettledText() async throws {
            try await withVault { selected, library, store in
                try await store.enableIndependentJournalForTesting()
                let settled = UUID()
                let pending = UUID()
                let time = Date()
                for id in [settled, pending] {
                    try await store.beginDictationJournal(
                        id: id, createdAt: time, language: "en", mode: nil, appName: nil, bundleID: nil,
                        expiresAt: nil, audioExpiresAt: nil)
                    try await store.finishDictationJournal(
                        id: id,
                        text: DictationTextFields(
                            rawText: "raw", cleanedText: id == settled ? "shown" : "pending",
                            engine: nil, language: "en", audioMilliseconds: nil, decodeMilliseconds: nil))
                }
                try await store.setDictationOutcome(id: settled, .inserted)
                let output = try await VaultExchange.export(
                    .everything, from: store, into: selected, protecting: [library], at: time,
                    waitForWork: {}, waitForHistory: {})
                let data = try Data(contentsOf: output.appending(path: "dictations.jsonl"))
                let row = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                #expect(row["id"] as? String == settled.uuidString.lowercased())
                #expect(row["text"] as? String == "shown")
                try await store.discardDictation(id: pending)
            }
        }
    #endif

    @Test func managedReexportRetiresPurgedNotesAndOldGitHistory() async throws {
        try await withVault { selected, library, store in
            let time = Date(timeIntervalSince1970: 1_800_000_000)
            let id = try await store.createNote(title: "Retained", body: "before", at: time)
            _ = try await store.commitNote(
                id: id, title: "Retained", body: "current", author: .owner,
                at: time.addingTimeInterval(5))
            let purged = try await store.createNote(title: "Purged", body: "retire me", at: time)
            let output = try await VaultExchange.export(
                .obsidian(includeHistory: true), from: store, into: selected,
                protecting: [library], at: time.addingTimeInterval(10), waitForWork: {}, waitForHistory: {})
            let repository = output.appending(path: "History.git")
            let rendered = try Data(contentsOf: output.appending(path: "Retained.md"))
            #expect(try git(repository, ["show", "HEAD:Retained.md"]) == rendered)
            let earlier = try git(repository, ["log", "--format=%H", "--", "Retained.md"])
            let commits = String(decoding: earlier, as: UTF8.self).split(separator: "\n")
            let oldest = try #require(commits.last)
            let old = String(decoding: try git(repository, ["show", "\(oldest):Retained.md"]), as: UTF8.self)
            #expect(old.contains("before"))

            try await store.deleteNoteNow(id: purged)
            let replaced = try await VaultExchange.export(
                .obsidian(includeHistory: false), from: store, into: selected,
                protecting: [library], at: time.addingTimeInterval(15), waitForWork: {}, waitForHistory: {})
            #expect(replaced == output)
            #expect(try Data(contentsOf: output.appending(path: "Retained.md")) == rendered)
            #expect(!FileManager.default.fileExists(atPath: repository.path))
            #expect(!FileManager.default.fileExists(atPath: output.appending(path: "Purged.md").path))
        }
    }

    @Test func repickReportsUnreceiptedStageWithoutTouchingUnknownFiles() async throws {
        try await withVault { selected, library, store in
            let stage = try VaultRoot(picked: selected, protecting: [library]).makeStaging()
            let leftover = selected.appending(path: stage.name).appending(path: "unknown")
            let bytes = Data("private".utf8)
            try bytes.write(to: leftover)
            await #expect(throws: VaultRoot.PossibleRemnants.self) {
                _ = try await VaultExchange.export(
                    .everything, from: store, into: selected, protecting: [library], at: Date(),
                    waitForWork: {}, waitForHistory: {})
            }
            #expect(try Data(contentsOf: leftover) == bytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: selected.path) == [stage.name])
        }
    }

    @Test func elapsedRetentionBlocksPublicationWithoutASweep() async throws {
        try await withVault { selected, library, store in
            let time = Date(timeIntervalSince1970: 1_800_000_000)
            let expiry = time.addingTimeInterval(30 * 86_400)
            for offset in [-31 * 86_400, 0, 60] {
                _ = try await store.insertDictation(
                    rawText: "entry", cleanedText: nil, bundleID: nil,
                    createdAt: time.addingTimeInterval(Double(offset)))
            }
            #expect(try await store.vaultDictationExportExpiry(at: time) == expiry)
            await #expect(throws: VaultExportError.invalidated) {
                _ = try await VaultExchange.export(
                    .everything, from: store, into: selected, protecting: [library], at: time,
                    now: { expiry }, waitForWork: {}, waitForHistory: {})
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: selected.path).isEmpty)
            let output = try await VaultExchange.export(
                .everything, from: store, into: selected, protecting: [library], at: time,
                now: { expiry.addingTimeInterval(-1) }, waitForWork: {}, waitForHistory: {})
            let rows = try String(contentsOf: output.appending(path: "dictations.jsonl"), encoding: .utf8)
            #expect(rows.split(separator: "\n").count == 2)
        }
    }

    @Test func opaqueOnlyImportExportsInertFilesAndReexportRetiresForgottenPayloads() async throws {
        try await withVault { selected, library, store in
            let input = selected.deletingLastPathComponent().appending(path: "Input", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: input.appending(path: "Plans"), withIntermediateDirectories: true)
            let originals = [
                "Plans/Map.canvas": Data([0xEF, 0xBB, 0xBF, 0, 0xFF, 13, 10]),
                "Plans/Map.base": Data([0xFE, 0, 0x80, 10]),
            ]
            for (name, bytes) in originals { try bytes.write(to: input.appending(path: name)) }
            let sourceID = try await importOpaqueSource(input, protecting: library, store: store)
            #expect(try await store.vaultImportTitleKeys().isEmpty)

            func export(_ selection: VaultExportSelection) async throws -> URL {
                try await VaultExchange.export(
                    selection, from: store, into: selected, protecting: [library], at: Date(),
                    waitForWork: {}, waitForHistory: {})
            }
            let markdown = try await export(.obsidian(includeHistory: false))
            #expect(try FileManager.default.contentsOfDirectory(atPath: markdown.path).isEmpty)
            let bundle = try await export(.everything)
            let metadata = bundle.appending(path: "source-assets.jsonl")
            let rows = try Data(contentsOf: metadata).split(separator: 10)
            try #require(rows.count == originals.count)
            var exported = Set<String>()
            for row in rows {
                let record = try #require(JSONSerialization.jsonObject(with: Data(row)) as? [String: Any])
                let name = try #require(record["originalRelativeName"] as? String)
                let bytes = try #require(originals[name])
                let id = try #require(record["id"] as? String)
                let path = "opaque-assets/\(id).bin"
                #expect(record["sourceID"] as? String == sourceID)
                #expect(record["kind"] as? String == (name as NSString).pathExtension)
                #expect(record["payloadPath"] as? String == path)
                #expect(try Data(contentsOf: bundle.appending(path: path)) == bytes)
                exported.insert(name)
            }
            #expect(exported == Set(originals.keys))

            let preview = try #require(try await store.vaultForgetPreview(sourceID: sourceID))
            #expect(preview.noteCount == 0)
            #expect(preview.opaqueAssetCount == 2)
            #expect(
                try await store.forgetVaultSource(confirming: preview) == .forgotten(noteIDs: [], cleanupPending: false)
            )
            #expect(try await export(.everything) == bundle)
            #expect(try Data(contentsOf: metadata).isEmpty)
            #expect(try Data(contentsOf: bundle.appending(path: "sources.jsonl")).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: bundle.appending(path: "opaque-assets").path))
            for (name, bytes) in originals { #expect(try Data(contentsOf: input.appending(path: name)) == bytes) }
        }
    }

    @MainActor private func importOpaqueSource(_ input: URL, protecting library: URL, store: LocalStore) async throws
        -> String
    {
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        let review = try #require(coordinator.prepare(picked: input, protecting: [library]))
        await review.value
        #expect(coordinator.preview?.opaqueAssets == 2)
        #expect(coordinator.preview?.notes == 0)
        let importTask = coordinator.start(trustingText: false, verifyRecovery: { true })
        let apply = try #require(importTask)
        await apply.value
        try #require(coordinator.phase == .completed)
        return try #require(coordinator.sources.first).sourceID
    }

    /// The real parse, review, store and exports together: a link on a later line of a paragraph keeps its target, and
    /// only its destination changes. A link by reference has none to change, so the export counts it.
    @Test func linksOnLaterLinesSurviveImportAndBothExports() async throws {
        try await withVault { selected, library, store in
            let input = selected.deletingLastPathComponent().appending(path: "Input", directoryHint: .isDirectory)
            for folder in ["Here", "Else"] {
                try FileManager.default.createDirectory(
                    at: input.appending(path: folder), withIntermediateDirectories: true)
            }
            let link = "[b](../Else/Small.md)"
            let page = "- [ ] do\r\n      👩🏽‍💻 \(link) end\r\n\(link)\r\n\r\n> a\\\r\n\t\(link) `[[Small]]`\r\n"
            try Data(page.utf8).write(to: input.appending(path: "Here/Page.md"))
            try Data("small".utf8).write(to: input.appending(path: "Else/Small.md"))
            try await importNotes(input, protecting: library, store: store)

            let imported = page.replacing("../Else/Small.md", with: "Small.md")
            let id = try #require(try await store.noteID(forTitleKey: "page"))
            let small = try #require(try await store.noteID(forTitleKey: "small"))
            let reviewed = try #require(try await store.vaultReviewedLinks(noteID: id, matching: imported))
            #expect(reviewed.occurrences.count == 3)
            for (range, target) in reviewed.occurrences {
                #expect((imported as NSString).substring(with: range) == "[b](Small.md)")
                #expect(target == .note(small))
            }
            _ = try await store.createNote(
                title: "Own", body: "- a\n    [b](Small.md) [b][r]\n\n[r]: Small.md\n", at: Date())

            let linksLeft = Mutex(0)
            let vault = try await VaultExchange.export(
                .obsidian(includeHistory: true), from: store, into: selected, protecting: [library], at: Date(),
                reportLinksLeft: { count in linksLeft.withLock { $0 = count } }, waitForWork: {}, waitForHistory: {})
            let exported = try String(contentsOf: vault.appending(path: "Here/Page.md"), encoding: .utf8)
            #expect(exported.hasSuffix(imported.replacing("(Small.md)", with: "(../Else/Small)")))
            let own = try String(contentsOf: vault.appending(path: "Own.md"), encoding: .utf8)
            #expect(own.hasSuffix("- a\n    [b](Else/Small) [b][r]\n\n[r]: Small.md\n"))
            #expect(linksLeft.withLock { $0 } == 1)

            let bundle = try await VaultExchange.export(
                .everything, from: store, into: selected, protecting: [library], at: Date(),
                waitForWork: {}, waitForHistory: {})
            let rows = try Data(contentsOf: bundle.appending(path: "note-links.jsonl")).split(separator: 10)
                .map { try #require(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]) }
                .filter { $0["noteID"] as? String == id }
            #expect(rows.count == 3)
            for row in rows {
                let start = try #require(row["start"] as? Int)
                let end = try #require(row["end"] as? Int)
                let range = NSRange(location: start, length: end - start)
                #expect((imported as NSString).substring(with: range) == "[b](Small.md)")
            }
        }
    }

    /// The index has no target, or no row at all, for a link to nothing. The note's other links are rewritten still.
    @Test func aLinkToNothingLeavesTheOthersRewritten() async throws {
        try await withVault { selected, library, store in
            let input = selected.deletingLastPathComponent().appending(path: "Input", directoryHint: .isDirectory)
            for folder in ["Here", "Else"] {
                try FileManager.default.createDirectory(
                    at: input.appending(path: folder), withIntermediateDirectories: true)
            }
            let page = "- a\n    [b](../Else/Small.md) [[Nowhere]] [gone](Gone.md)\n"
            try Data(page.utf8).write(to: input.appending(path: "Here/Page.md"))
            try Data("small".utf8).write(to: input.appending(path: "Else/Small.md"))
            try await importNotes(input, protecting: library, store: store, unresolved: 2)
            let time = Date()
            let trashed = try await store.createNote(title: "Trashed", at: time)
            let deleted = try await store.createNote(title: "Deleted", at: time)
            let body = "[[Small]] [[Ghost]] [[Trashed]] [[Deleted]] [w](https://example.com) [h](#h)\n"
            _ = try await store.createNote(title: "Own", body: body, at: time)
            _ = try await store.trashNote(id: trashed, at: time)
            try await store.deleteNoteNow(id: deleted)

            let linksLeft = Mutex(-1)
            let vault = try await VaultExchange.export(
                .obsidian(includeHistory: true), from: store, into: selected, protecting: [library], at: Date(),
                reportLinksLeft: { count in linksLeft.withLock { $0 = count } }, waitForWork: {}, waitForHistory: {})
            let history = vault.appending(path: "History.git")
            for (path, text) in [
                ("Here/Page.md", "- a\n    [b](../Else/Small) [[Nowhere]] [gone](Gone.md)\n"),
                ("Own.md", body.replacing("[[Small]]", with: "[[Else/Small]]")),
            ] {
                let bytes = try Data(contentsOf: vault.appending(path: path))
                #expect(String(decoding: bytes, as: UTF8.self).hasSuffix(text))
                #expect(try git(history, ["show", "HEAD:\(path)"]) == bytes)
            }
            #expect(linksLeft.withLock { $0 } == 0)
        }
    }

    /// A note that 0.0.2 indexed, with its ranges: each link is recorded where the one before it is, and the first one
    /// has an empty range. Its links stay as written, in the snapshot and in the history, until the note is saved.
    @Test func aNoteWithOldRangesIsExportedAsWritten() async throws {
        struct OldRanges: NoteIndexing {
            func index(title: String, body: String) -> NoteIndexInput {
                var input = NoteIndexInput()
                input.links = [("day 1", 8, 8), ("day 2", 8, 27), ("day 3", 28, 47)].map {
                    IndexedLink(kind: .link, targetText: $0.0, targetKey: $0.0, start: $0.1, end: $0.2)
                }
                return input
            }
        }
        try await withVault { selected, library, store in
            let time = Date(timeIntervalSince1970: 1_800_000_000)
            for day in 1...3 { _ = try await store.createNote(title: "Day \(day)", at: time) }
            await store.setNoteIndexer(OldRanges())
            let body = "Links:\\\n[Day 1](Day%201.md)\n[Day 2](Day%202.md)\n[Day 3](Day%203.md)\n"
            let id = try await store.createNote(title: "Days", body: body, at: time)
            await store.setNoteIndexer(NoteIndexAdapter())

            let linksLeft = Mutex(0)
            func export() async throws -> URL {
                try await VaultExchange.export(
                    .obsidian(includeHistory: true), from: store, into: selected, protecting: [library], at: Date(),
                    reportLinksLeft: { count in linksLeft.withLock { $0 = count } }, waitForWork: {},
                    waitForHistory: {})
            }
            var vault = try await export()
            let old = try Data(contentsOf: vault.appending(path: "Days.md"))
            #expect(String(decoding: old, as: UTF8.self).hasSuffix(body))
            #expect(linksLeft.withLock { $0 } == 3)

            _ = try await store.commitNote(
                id: id, title: "Days", body: body + "end\n", author: .owner, at: time.addingTimeInterval(5))
            vault = try await export()
            let new = try String(contentsOf: vault.appending(path: "Days.md"), encoding: .utf8)
            #expect(new.hasSuffix(body.replacing(".md)", with: ")") + "end\n"))
            #expect(linksLeft.withLock { $0 } == 0)
            let history = vault.appending(path: "History.git")
            let commits = String(
                decoding: try git(history, ["log", "--format=%H", "--", "Days.md"]), as: UTF8.self
            ).split(separator: "\n")
            let first = try #require(commits.last)
            #expect(try git(history, ["show", "\(first):Days.md"]) == old)
        }
    }

    @MainActor private func importNotes(
        _ input: URL, protecting library: URL, store: LocalStore, unresolved: Int = 0
    ) async throws {
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        await (try #require(coordinator.prepare(picked: input, protecting: [library]))).value
        #expect(coordinator.preview?.unresolvedLinks == unresolved)
        await (try #require(coordinator.start(trustingText: false, verifyRecovery: { true }))).value
        try #require(coordinator.phase == .completed)
    }

    @Test func exportEverythingPublishesOnlySupportedTablesAndPayloads() async throws {
        try await withVault { selected, library, store in
            let time = Date()
            let id = UUID()
            let raw = "hidden original sentinel"
            let cleaned = "superseded cleanup sentinel"
            let app = "source application sentinel"
            try await store.beginDictationJournal(
                id: id, createdAt: time, language: "en", mode: "pushToTalk", appName: app, bundleID: nil,
                expiresAt: nil, audioExpiresAt: nil)
            try await store.appendJournal(id: id, samples: Array(repeating: 0.25, count: 16_000))
            try await store.finishDictationJournal(
                id: id,
                text: DictationTextFields(
                    rawText: raw, cleanedText: cleaned, engine: "parakeetUltra", language: "en",
                    audioMilliseconds: 1_000, decodeMilliseconds: 120))
            try await store.setCorrectedText(id: id.uuidString.lowercased(), text: "explicit correction")
            try #require(try await store.dictationAudioCount(createdBefore: time) == 1)
            let meeting = "private meeting sentinel"
            _ = try await store.createMeeting(
                createdAt: time, title: meeting, sourceApp: nil, inPerson: true, language: nil,
                calendarSeriesKey: nil, occurrenceDate: nil)
            let ask = "private ask sentinel"
            let message = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: ask, sentAt: time, lookIn: .init(shipped: [.dictations]))
            _ = try await store.createConversation(firstVersion: message, attachments: [], at: time)
            let removed = "purged note sentinel"
            let note = try await store.createNote(title: "Remove me", body: removed, at: time)
            try await store.deleteNoteNow(id: note)
            let key = try #require(try await store.pendingVaultRecoveryKey())
            let output = try await VaultExchange.export(
                .everything, from: store, into: selected, protecting: [library], at: time,
                waitForWork: {}, waitForHistory: {})
            let manifest = try JSONSerialization.jsonObject(
                with: Data(contentsOf: output.appending(path: "export.json")))
            let object = try #require(manifest as? [String: Any])
            let tables = try #require(object["tables"] as? [[String: Any]])
            let expected: Set<String> = [
                "dictations.jsonl", "notes.jsonl", "note-versions.jsonl", "note-links.jsonl", "note-attachments.jsonl",
                "sources.jsonl", "source-assets.jsonl", "folders.jsonl", "tags.jsonl", "note-tags.jsonl",
                "note-aliases.jsonl", "property-types.jsonl", "note-properties.jsonl", "dictionary-entries.jsonl",
                "dictionary-aliases.jsonl", "snippets.jsonl",
            ]
            #expect(Set(tables.compactMap { $0["file"] as? String }) == expected)
            let files = try FileManager.default.contentsOfDirectory(atPath: output.path)
            try #require(Set(files) == expected.union(["export.json"]))
            let forbidden = [raw, cleaned, app, meeting, ask, removed]
            for file in files {
                let bytes = try Data(contentsOf: output.appending(path: file))
                #expect(forbidden.allSatisfy { bytes.range(of: Data($0.utf8)) == nil }, "Private data in \(file)")
                if bytes.range(of: Data(key.utf8)) != nil { Issue.record("Recovery data in \(file)") }
            }
            let dictation = try String(contentsOf: output.appending(path: "dictations.jsonl"), encoding: .utf8)
            #expect(dictation.contains("explicit correction"))
        }
    }

    private func withVault(_ body: (URL, URL, LocalStore) async throws -> Void) async throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let parent = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-vault-exchange-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: parent) }
        let selected = parent.appending(path: "Destination", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        let library = parent.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        try await body(selected, library, store)
        await store.close()
    }

    private func git(_ repository: URL, _ arguments: [String]) throws -> Data {
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["--git-dir=\(repository.path)"] + arguments
        process.standardOutput = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return bytes
    }
}
