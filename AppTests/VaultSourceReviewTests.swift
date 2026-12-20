import CryptoKit
import Darwin
import Foundation
import HaloCore
import HaloData
import Synchronization
import Testing

@testable import Halo

@Suite struct VaultSourceReviewTests {
    #if DEBUG
        @Test func reviewRechecksAdmissionBetweenScanAndPlanning() async throws {
            try await fixture { base in
                try Data("Note".utf8).write(to: base.appending(path: "Note.md"))
                let root = try VaultRoot(picked: base, protecting: [])
                let counters = Mutex((didScan: false, startedAnotherStep: false))
                await #expect(throws: CancellationError.self) {
                    try await VaultWorkTrace.$observer.withValue({ event in
                        counters.withLock { state in
                            if case .count(.scanned, _, _) = event { state.didScan = true }
                            if case .step = event, state.didScan { state.startedAnotherStep = true }
                        }
                    }) {
                        try await VaultSourceReview.prepare(in: root, taken: [], byteBudget: 256) {
                            if counters.withLock({ $0.didScan }) { throw CancellationError() }
                        }
                    }
                }
                #expect(counters.withLock { $0.didScan && !$0.startedAnotherStep })
            }
        }
    #endif

    @Test func reviewBindsOnlyAcceptedPayloads() async throws {
        try await fixture { base in
            let note = Data("See ![[Shot.png]].\n".utf8)
            let png = Data([0x89, 0x50, 0x4E, 0x47])
            let opaque = Data([0x00, 0xFF])
            try note.write(to: base.appending(path: "Note.md"))
            try png.write(to: base.appending(path: "Shot.png"))
            try png.write(to: base.appending(path: "Unused.png"))
            try opaque.write(to: base.appending(path: "Board.canvas"))

            let root = try VaultRoot(picked: base, protecting: [])
            let review = try await VaultSourceReview.prepare(in: root, taken: [], byteBudget: note.count + 6)
            #expect(review.preparation.notes.map(\.path) == ["Note.md"])
            #expect(review.preparation.attachments.map(\.path) == ["Shot.png"])
            #expect(review.preparation.opaque == ["Board.canvas"])
            #expect(review.preparation.skipped == ["Unused.png"])
            #expect(
                review.digests == [
                    "Note.md": Data(SHA256.hash(data: note)),
                    "Shot.png": Data(SHA256.hash(data: png)),
                    "Board.canvas": Data(SHA256.hash(data: opaque)),
                ])
            #expect(try await review.revalidate() == ["Note.md": note, "Shot.png": png, "Board.canvas": opaque])
        }
    }

    @Test func retriesKeepBatchIDsAndOnlyResolveAcceptedNotes() async throws {
        try await fixture { base in
            let body = "[[Plan]] [[Missing]] [[Rejected]] [[Plan]]"
            try Data(body.utf8).write(to: base.appending(path: "Home.md"))
            try Data("plan".utf8).write(to: base.appending(path: "Plan.md"))
            try Data([0xff]).write(to: base.appending(path: "Rejected.md"))
            try Data([1]).write(to: base.appending(path: "Board.base"))
            let root = try VaultRoot(picked: base, protecting: [])
            let review = try await VaultSourceReview.prepare(in: root, taken: ["plan", "missing"], byteBudget: 256)
            let entries = review.entries
            #expect(Set(entries.keys) == ["Home.md", "Plan.md", "Board.base"])
            let target = try #require(entries["Plan.md"]?.objectID)
            let links = try #require(review.occurrences["Home.md"])
            #expect(links.map(\.targetNoteID) == [target, nil, nil, target])
            let home = try #require(review.preparation.notes.first { $0.path == "Home.md" })
            #expect(links.map(\.targetRange) == home.occurrences.map(\.range))
            #expect(try await review.revalidate()["Home.md"] == Data(body.utf8))
            #expect(review.entries == entries)
            #expect(review.occurrences["Home.md"] == links)

            let fresh = try await VaultSourceReview.prepare(in: root, taken: ["plan", "missing"], byteBudget: 256)
            #expect(fresh.sourceID != review.sourceID)
            for (path, entry) in entries {
                let replacement = try #require(fresh.entries[path])
                #expect(replacement.entryID != entry.entryID)
                #expect(replacement.objectID != entry.objectID)
            }
        }
    }

    @Test func verifiedTrustBindsExactBytesAndExcludesClippings() async throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(resolved) }
        let base = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let picked = base.appending(path: "Picked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let owned = picked.appending(path: "Owned.md")
        let original = Data("My note".utf8)
        try original.write(to: owned)
        let clipping = "---\nsource: https://example.com\n---\nClipped text"
        try Data(clipping.utf8).write(to: picked.appending(path: "Clip.md"))
        let library = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let root = try VaultRoot(picked: picked, protecting: [library])
        let review = try await VaultSourceReview.prepare(in: root, taken: [], byteBudget: 256)
        try Data("My edit".utf8).write(to: owned)
        await #expect(throws: VaultSourceReview.RevalidationError.sourceChanged) {
            try await review.verify(trustingText: true)
        }
        try original.write(to: owned)
        let batch = try await review.verify(trustingText: true)
        let now = Date()
        try await store.beginVaultImport(sourceID: review.sourceID, at: now)
        for note in batch.notes { try await store.importVaultNote(note.note, attachments: note.attachments, at: now) }
        try await store.finishVaultImport(sourceID: review.sourceID)
        let ownID = try #require(review.entries["Owned.md"]?.objectID)
        let clipID = try #require(review.entries["Clip.md"]?.objectID)
        #expect(try await store.noteTaintRuns(id: ownID).isEmpty)
        #expect(
            try await store.noteTaintRuns(id: clipID) == [
                .init(start: 0, end: clipping.utf16.count, label: .thirdParty)
            ])
        await store.close()
    }

    @Test func revalidationRejectsSameSizeEditsAndNewFiles() async throws {
        try await fixture { base in
            let note = base.appending(path: "Note.md")
            let original = Data("one".utf8)
            try original.write(to: note)
            let root = try VaultRoot(picked: base, protecting: [])
            let review = try await VaultSourceReview.prepare(in: root, taken: [], byteBudget: 16)

            try Data("two".utf8).write(to: note)
            await #expect(throws: VaultSourceReview.RevalidationError.sourceChanged) { try await review.revalidate() }

            try original.write(to: note)
            let accepted = try await review.revalidate()
            try original.write(to: base.appending(path: "Other.md"))
            await #expect(throws: VaultSourceReview.RevalidationError.sourceChanged) { try await review.revalidate() }
            #expect(accepted == ["Note.md": original])
        }
    }

    @Test func revalidationKeepsThePickedDirectory() async throws {
        try await fixture { base in
            let picked = base.appending(path: "Picked", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
            let original = Data("one".utf8)
            try original.write(to: picked.appending(path: "Note.md"))
            let review = try await VaultSourceReview.prepare(
                in: VaultRoot(picked: picked, protecting: []), taken: [], byteBudget: 16)

            try FileManager.default.moveItem(at: picked, to: base.appending(path: "Moved"))
            try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
            try Data("two".utf8).write(to: picked.appending(path: "Note.md"))
            #expect(try await review.revalidate() == ["Note.md": original])
        }
    }

    @Test func opaqueReadsCanStopBetweenChunksDuringReviewAndVerification() async throws {
        actor Checkpoints {
            var count = 0

            func check() throws {
                count += 1
                if count == 8 { throw CancellationError() }
            }
        }

        try await fixture { base in
            let bytes = Data(repeating: 0xFF, count: 1_048_576)
            try bytes.write(to: base.appending(path: "Board.canvas"))
            let root = try VaultRoot(picked: base, protecting: [])
            let scanning = Checkpoints()
            await #expect(throws: CancellationError.self) {
                try await VaultSourceReview.prepare(in: root, taken: [], byteBudget: bytes.count) {
                    try await scanning.check()
                }
            }
            let review = try await VaultSourceReview.prepare(in: root, taken: [], byteBudget: bytes.count)
            let verifying = Checkpoints()
            await #expect(throws: CancellationError.self) {
                try await review.verify(trustingText: false) { try await verifying.check() }
            }
            #expect(try await review.revalidate() == ["Board.canvas": bytes])
        }
    }

    @Test func oversizedOpaqueFilesAreExcludedBeforeReviewWithoutConsumingTheBudget() async throws {
        try await fixture { base in
            let oversized = ["A.base", "B.canvas", "Photo.png"]
            try Data("![[Photo.png]]".utf8).write(to: base.appending(path: "Note.md"))
            for name in oversized {
                let file = base.appending(path: name)
                try Data().write(to: file)
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.truncate(atOffset: UInt64(LocalStore.vaultImportAssetByteLimit + 1))
            }
            let small = Data([0, 0xFF])
            try small.write(to: base.appending(path: "C.canvas"))
            let review = try await VaultSourceReview.prepare(
                in: VaultRoot(picked: base, protecting: []), taken: [], byteBudget: 100_000_000)
            #expect(review.preparation.oversized == oversized)
            #expect(review.preparation.opaque == ["C.canvas"])
            #expect(try await review.revalidate() == ["C.canvas": small, "Note.md": Data("![[Photo.png]]".utf8)])
        }
    }

    @Test func reviewReportsAFileThatExceedsTheReadBudget() async throws {
        try await fixture { base in
            try Data("too large".utf8).write(to: base.appending(path: "Large.md"))
            try Data("ok".utf8).write(to: base.appending(path: "Small.md"))
            let root = try VaultRoot(picked: base, protecting: [])
            let review = try await VaultSourceReview.prepare(in: root, taken: [], byteBudget: 4)
            #expect(review.preparation.notes.map(\.path) == ["Small.md"])
            #expect(review.preparation.oversized == ["Large.md"])
            #expect(review.preparation.unreadable.isEmpty)
            #expect(Set(review.digests.keys) == ["Small.md"])
        }
    }

    private func fixture(_ run: (URL) async throws -> Void) async throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(resolved) }
        let base = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        try await run(base)
    }
}
