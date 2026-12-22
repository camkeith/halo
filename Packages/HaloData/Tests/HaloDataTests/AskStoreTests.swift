import CryptoKit
import Darwin
import Foundation
import GRDB
import HaloCore
import Synchronization
import Testing

@testable import HaloData

@Suite struct AskStoreTests {
    /// Brief case 1: an edit drops one of two files and is sent; switching back shows both files and the first answer.
    @Test func editRemovesOneOfTwoFilesAndSwitchingBackShowsBoth() async throws {
        try await withAskStore { store, fixture in
            let plan = askDraft("plan contents")
            let notes = askDraft("notes contents")
            var thread = try await askChat(
                store, text: "compare these", drafts: [(plan, "plan.txt"), (notes, "notes.txt")],
                answer: "first answer")
            let first = try #require(thread.selectedPath().first)
            let editedEdit = thread.edit(
                versionID: first.id, text: "compare these", attachments: [askRef(plan, "plan.txt")],
                at: askEpoch.addingTimeInterval(60))
            let edited = try #require(editedEdit)
            try await store.addVersion(turnID: edited.turnID, version: edited, attachments: [], select: true)
            try await askAnswer(store, versionID: edited.id, text: "second answer")

            thread = try #require(try await store.conversation(id: thread.id))
            #expect(thread.selectedPath().map(\.attachments.count) == [1])
            #expect(thread.selectedPath().first?.reply?.text == "second answer")
            #expect(thread.versionLabel(turnID: edited.turnID) == "2/2")

            try await store.selectVersion(id: first.id)
            thread = try #require(try await store.conversation(id: thread.id))
            let shown = try #require(thread.selectedPath().first)
            #expect(shown.id == first.id)
            #expect(shown.attachments.map(\.name) == ["plan.txt", "notes.txt"])
            #expect(shown.reply?.text == "first answer")
            #expect(try await store.blobData(hash: notes.hash) == Data("notes contents".utf8))
            #expect(attachmentFiles(fixture).count == 2)
        }
    }

    /// Brief case 2: an edit adds a file; switching back does not show it.
    @Test func editAddsAFileAndSwitchingBackDoesNotShowIt() async throws {
        try await withAskStore { store, fixture in
            let plan = askDraft("plan contents")
            var thread = try await askChat(store, text: "read this", drafts: [(plan, "plan.txt")])
            let first = try #require(thread.selectedPath().first)
            let extra = askDraft("budget contents")
            let editedEdit = thread.edit(
                versionID: first.id, text: "read this",
                attachments: [askRef(plan, "plan.txt"), askRef(extra, "budget.txt")], at: askEpoch)
            let edited = try #require(editedEdit)
            try await store.addVersion(turnID: edited.turnID, version: edited, attachments: [extra], select: true)
            thread = try #require(try await store.conversation(id: thread.id))
            #expect(thread.selectedPath().first?.attachments.map(\.name) == ["plan.txt", "budget.txt"])

            try await store.selectVersion(id: first.id)
            thread = try #require(try await store.conversation(id: thread.id))
            #expect(thread.selectedPath().first?.attachments.map(\.name) == ["plan.txt"])
            #expect(try await askCount(store, "ask_blob") == 2)
            #expect(attachmentFiles(fixture).count == 2)
        }
    }

    /// Brief case 3: Trash then Undo restores every version with its attachments.
    @Test func trashAndUndoRestoreEveryVersionWithItsAttachments() async throws {
        try await withAskStore { store, fixture in
            let a = askDraft("a contents")
            let b = askDraft("b contents")
            let c = askDraft("c contents")
            var thread = try await askChat(store, text: "three files", drafts: [(a, "a.txt"), (b, "b.txt")])
            let first = try #require(thread.selectedPath().first)
            let editedEdit = thread.edit(
                versionID: first.id, text: "three files", attachments: [askRef(c, "c.txt")], at: askEpoch)
            let edited = try #require(editedEdit)
            try await store.addVersion(turnID: edited.turnID, version: edited, attachments: [c], select: true)
            try await askAnswer(store, versionID: edited.id, text: "second")
            let before = try #require(try await store.conversation(id: thread.id))

            let set = try await store.trashConversation(id: thread.id, at: askEpoch.addingTimeInterval(10))
            #expect(try await store.recentConversations(limit: 10).isEmpty)
            #expect(try await store.trashRows().map(\.kind) == [.chat])
            try await store.undoChangeSet(id: set, at: askEpoch.addingTimeInterval(20))

            #expect(try await store.recentConversations(limit: 10).map(\.id) == [thread.id])
            #expect(try await store.trashRows().isEmpty)
            thread = try #require(try await store.conversation(id: thread.id))
            #expect(thread == before)
            #expect(thread.turns[0].versions.map(\.attachments.count) == [2, 1])
            #expect(thread.turns[0].versions.compactMap(\.reply?.text) == ["answer", "second"])
            for draft in [a, b, c] {
                #expect(try await store.blobData(hash: draft.hash).isEmpty == false)
            }
            #expect(attachmentFiles(fixture).count == 3)
        }
    }

    @Test func theSamePDFInTwoChatsIsOneRowAndOneFile() async throws {
        try await withAskStore { store, fixture in
            let pdf = AskDraftAttachment(data: Data("%PDF-1.7 fixture".utf8), kind: "pdf", pageCount: 14)
            let first = try await askChat(store, text: "first", drafts: [(pdf, "Q3 plan.pdf")])
            let second = try await askChat(store, text: "second", drafts: [(pdf, "copy.pdf")])
            #expect(try await askCount(store, "ask_blob") == 1)
            #expect(attachmentFiles(fixture).count == 1)
            #expect(try await askCount(store, "ask_version_attachment") == 2)

            // A link another chat holds keeps the content when one chat is deleted for good.
            try await store.deleteConversationNow(id: first.id)
            #expect(try await askCount(store, "ask_blob") == 1)
            #expect(attachmentFiles(fixture).count == 1)
            #expect(try await store.blob(hash: pdf.hash)?.pageCount == 14)
            #expect(try await store.blobData(hash: pdf.hash) == Data("%PDF-1.7 fixture".utf8))

            // Deleting the last link removes the row and the file.
            try await store.deleteConversationNow(id: second.id)
            #expect(try await askCount(store, "ask_blob") == 0)
            #expect(attachmentFiles(fixture).isEmpty)
            #expect(try await store.blob(hash: pdf.hash) == nil)
            await #expect(throws: StoreError.invalidAttachment) { try await store.blobData(hash: pdf.hash) }
        }
    }

    /// The same bytes first as a file Halo can't read, then renamed or pasted as text: the stored content takes the
    /// readable card's text, once, and a later unreadable card does not clear it.
    @Test func contentStoredWithoutTextTakesAReadableCardsText() async throws {
        try await withAskStore { store, fixture in
            let bytes = Data("orchard plan".utf8)
            let opaque = AskDraftAttachment(data: bytes, kind: "file")
            let readable = AskDraftAttachment(
                data: bytes, kind: "text", uti: "public.plain-text", extractedText: "orchard plan", lineCount: 1)
            try await askChat(store, text: "opaque", drafts: [(opaque, "notes")])
            #expect(try await store.blob(hash: opaque.hash)?.extractedText == nil)

            try await askChat(store, text: "renamed", drafts: [(readable, "notes.txt")])
            try await askChat(store, text: "opaque again", drafts: [(opaque, "notes")])
            let blob = try #require(try await store.blob(hash: opaque.hash))
            #expect(blob.extractedText == "orchard plan")
            #expect(blob.kind == "text")
            #expect(blob.lineCount == 1)
            #expect(try await askCount(store, "ask_blob") == 1)
            #expect(attachmentFiles(fixture).count == 1)
        }
    }

    @Test func aCardRemovedBeforeSendingLeavesNoRowAndNoFile() async throws {
        try await withAskStore { store, fixture in
            let kept = askDraft("kept")
            let removed = askDraft("removed before send")
            let thread = AskThread.start(
                text: "one file", attachments: [askRef(kept, "kept.txt")], lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(firstVersion: version, attachments: [kept, removed], at: askEpoch)
            #expect(try await store.blob(hash: removed.hash) == nil)
            #expect(try await askCount(store, "ask_blob") == 1)
            #expect(attachmentFiles(fixture).count == 1)
        }
    }

    @Test func aFailedSendRemovesTheFilesItWrote() async throws {
        try await withAskStore { store, fixture in
            let draft = askDraft("never committed")
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "lost", sentAt: askEpoch, lookIn: askScope(),
                attachments: [askRef(draft, "lost.txt")])
            await #expect(throws: StoreError.invalidChat) {
                try await store.appendTurn(
                    conversationID: "missing", parentVersionID: nil, version: version, attachments: [draft])
            }
            #expect(attachmentFiles(fixture).isEmpty)
            let blobs = try await askCount(store, "ask_blob")
            #expect(blobs == 0)
            // A version naming content with no stored row and no draft writes nothing.
            await #expect(throws: StoreError.invalidAttachment) {
                try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
            }
            let chats = try await askCount(store, "ask_conversation")
            #expect(chats == 0)
        }
    }

    @Test func aFileThatChangedAfterAttachingIsRefused() async throws {
        try await withAskStore { store, fixture in
            let source = fixture.support.appending(path: "owner-file.txt")
            try Data("as attached".utf8).write(to: source)
            let draft = try AskDraftAttachment(fileURL: source, kind: "text")
            try Data("edited later".utf8).write(to: source)
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "read it", sentAt: askEpoch, lookIn: askScope(),
                attachments: [askRef(draft, "owner-file.txt")])
            await #expect(throws: StoreError.invalidAttachment) {
                try await store.createConversation(firstVersion: version, attachments: [draft], at: askEpoch)
            }
            #expect(attachmentFiles(fixture).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func peerSweepDuringSendKeepsTheNewFileThroughReopen(atTransactionBegin: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let peer = fixture.store()
        let first = Mutex(true)
        let sweep: @Sendable () throws -> Void = {
            let run = first.withLock { flag in
                defer { flag = false }
                return flag
            }
            guard run else { return }
            let files = attachmentFiles(fixture)
            #expect(files.count == 1)
            _ = try writeOrphan(in: fixture.root.appending(path: "Attachments"))
            let swept = DispatchSemaphore(value: 0)
            Task.detached {
                defer { swept.signal() }
                do {
                    try await peer.open()
                    // A retention retry while the sender still owns the lease must remain pending.
                    try await peer.runRetention(at: askEpoch)
                } catch {
                    Issue.record(error)
                }
            }
            guard swept.wait(timeout: .now() + waitLimit(.seconds(15)) / .seconds(1)) == .success else {
                throw StoreError.fileSystem
            }
            #expect(attachmentFiles(fixture).contains(where: files.contains))
        }
        let sender = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: nil, includesAsk: true,
            beforeAskAttachmentDirectorySync: { _ in if !atTransactionBegin { try sweep() } })
        try await sender.open()
        if atTransactionBegin {
            let pool = try #require(await sender.pool)
            try await pool.writeWithoutTransaction { db in
                db.trace { event in
                    guard case .statement(let statement) = event, statement.sql.hasPrefix("BEGIN") else { return }
                    do { try sweep() } catch { Issue.record(error) }
                }
            }
        }
        let draft = askDraft("sent while another store sweeps")
        try await askChat(sender, text: "send", drafts: [(draft, "sent.txt")])
        #expect(await peer.askDeleteCleanupPending)
        #expect(attachmentFiles(fixture).count == 2)
        try await peer.runRetention(at: askEpoch)
        #expect(!(await peer.askDeleteCleanupPending))
        #expect(attachmentFiles(fixture).count == 1)
        await sender.close()
        await peer.close()

        try await peer.open()
        #expect(try await peer.blobData(hash: draft.hash) == Data("sent while another store sweeps".utf8))
        #expect(attachmentFiles(fixture).count == 1)
        await peer.close()
    }

    /// A store opened with the library's writer lease (the release topology) holds `flock(LOCK_EX)` on the root for
    /// its lifetime. Its own attachment locks on the same directory must not wait on, or be refused by, that lease.
    @Test func writerLeaseStoreSendsAttachmentsAndSweeps() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let legacy = fixture.store()
        try await legacy.open()
        await legacy.close()
        let store = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: nil, requiresRelocationWriterLease: true)
        try await store.open()
        let draft = askDraft("sent under the writer lease")
        // Every store call waits behind a hung send, so watch a flag rather than the store.
        let sent = Mutex(false)
        let send = Task.detached {
            defer { sent.withLock { $0 = true } }
            try await askChat(store, text: "send", drafts: [(draft, "sent.txt")])
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(15))
        while !sent.withLock({ $0 }) {
            guard ContinuousClock.now < deadline else {
                Issue.record("The send waited on the store's own writer lease")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await send.value
        let orphan = try writeOrphan(in: fixture.root.appending(path: "Attachments"))
        try await store.sweepAttachments()
        #expect(!(await store.askDeleteCleanupPending))
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(try await store.blobData(hash: draft.hash) == Data("sent under the writer lease".utf8))
        await store.close()
    }

    /// A child process that is starting holds a copy of every open descriptor until its exec. A lease that was only
    /// closed stayed locked through that copy, and the next sweep was refused and left the files behind.
    @Test func aDescriptorCopyDoesNotKeepTheAttachmentLease() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let copies = Mutex<[Int32]>([])
        defer { copies.withLock { for fd in $0 { _ = close(fd) } } }
        let store = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: nil, includesAsk: true,
            beforeAskAttachmentDirectorySync: { fd in copies.withLock { $0.append(dup(fd)) } })
        try await store.open()
        try await askChat(store, text: "send", drafts: [(askDraft("sent"), "sent.txt")])
        #expect(copies.withLock { $0.count } == 2)
        let orphan = try writeOrphan(in: fixture.root.appending(path: "Attachments"))
        try await store.sweepAttachments()
        #expect(!(await store.askDeleteCleanupPending))
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        await store.close()
    }

    @Test func peerReadBlockingTheSweepCheckpointKeepsOrphanBytesForRetry() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let peer = fixture.store()
        try await peer.open()
        let directory = fixture.root.appending(path: "Attachments")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let orphan = try writeOrphan(in: directory)
        let bytes = try Data(contentsOf: orphan)
        let (snapshot, ready) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let reading = Task {
            defer { ready.finish() }
            try await peer.withDatabase { db in
                _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ask_conversation")
                ready.finish()
                guard release.wait(timeout: .now() + waitLimit(.seconds(15)) / .seconds(1)) == .success else {
                    throw StoreError.fileSystem
                }
            }
        }
        defer { release.signal() }
        for await _ in snapshot {}
        try await askChat(store, text: "advance the WAL")
        await #expect(throws: StoreError.checkpointIncomplete) {
            try await store.sweepAttachments()
        }
        #expect((try? Data(contentsOf: orphan)) == bytes)
        release.signal()
        try await reading.value
        try await store.runRetention(at: askEpoch)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        await peer.close()
        await store.close()
    }

    @Test func commitFailureLeavesNewFileForTheNextSweep() async throws {
        try await withAskStore { store, fixture in
            // A deferred constraint fails in COMMIT, after the version-writing closure has returned.
            try await store.write { db in
                try db.execute(
                    sql: """
                        CREATE TABLE pending_test(chat TEXT REFERENCES ask_conversation(id) DEFERRABLE INITIALLY DEFERRED);
                        CREATE TRIGGER pending_test_failure AFTER INSERT ON ask_blob BEGIN
                          INSERT INTO pending_test(chat) VALUES ('missing');
                        END;
                        """)
            }
            let draft = askDraft("commit failure")
            await #expect(throws: DatabaseError.self) {
                try await askChat(store, text: "send", drafts: [(draft, "test.txt")])
            }
            #expect(try await askCount(store, "ask_blob") == 0)
            #expect(attachmentFiles(fixture).count == 1)
            try await store.runRetention(at: askEpoch)
            #expect(attachmentFiles(fixture).isEmpty)
        }
    }

    @Test func sweepKeepsARecognizableReplacementAtTheSamePath() async throws {
        try await withAskStore { _, fixture in
            let directory = fixture.root.appending(path: "Attachments")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let orphan = try writeOrphan(in: directory)
            let candidate = try #require(
                AskAttachmentCleanup.withDirectory(at: fixture.root) { fd in
                    try AskAttachmentCleanup.candidates(in: fd, keeping: [])
                }?.first)
            // Keep the old inode alive and install another authentic file with the same embedded UUID.
            try FileManager.default.moveItem(at: orphan, to: fixture.support.appending(path: "moved"))
            let id = try #require(UUID(uuidString: orphan.deletingPathExtension().lastPathComponent))
            try AttachmentFile.write(
                from: .data(Data("replacement".utf8)), to: orphan, fileID: id,
                fileKey: SymmetricKey(size: .bits256))
            let bytes = try Data(contentsOf: orphan)
            let removed = try AskAttachmentCleanup.withDirectory(at: fixture.root) { fd in
                try AskAttachmentCleanup.remove(candidate.name, in: fd, matching: candidate)
            }
            #expect(removed == false)
            #expect(try Data(contentsOf: orphan) == bytes)
        }
    }

    @Test func theOpenSweepRemovesOnlyUncommittedAttachmentFiles() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let draft = askDraft("stored")
        try await askChat(store, text: "keep", drafts: [(draft, "stored.txt")])
        let stored = attachmentFiles(fixture)
        // A file written for a send whose transaction never committed.
        let orphan = try writeOrphan(in: fixture.root.appending(path: "Attachments"))
        let unrelated = fixture.root.appending(path: "Attachments/\(UUID().uuidString.lowercased()).haloatt")
        let outside = try writeOrphan(in: fixture.support)
        let outsideBytes = try Data(contentsOf: outside)
        let linked = fixture.root.appending(path: "Attachments/\(outside.lastPathComponent)")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
        let mismatched = fixture.root.appending(path: "Attachments/\(UUID().uuidString.lowercased()).haloatt")
        try FileManager.default.copyItem(at: outside, to: mismatched)
        let directory = fixture.root.appending(path: "Attachments/archive.haloatt", directoryHint: .isDirectory)
        let nested = directory.appending(path: "keep.txt")
        let payload = Data("not an Ask attachment".utf8)
        try payload.write(to: unrelated)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try payload.write(to: nested)
        await store.close()

        let reopened = fixture.store()
        try await reopened.open()
        let kept = stored + [unrelated, directory, linked, mismatched].map(\.lastPathComponent)
        #expect(attachmentFiles(fixture) == kept.sorted())
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect((try? Data(contentsOf: unrelated)) == payload)
        #expect((try? Data(contentsOf: nested)) == payload)
        #expect(try Data(contentsOf: outside) == outsideBytes)
        #expect(try Data(contentsOf: mismatched) == outsideBytes)
        #expect(try await reopened.blobData(hash: draft.hash) == Data("stored".utf8))
        await reopened.close()
    }

    @Test(arguments: [false, true])
    func startupDoesNotFollowAnAttachmentsDirectoryLink(hasExpiredChat: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let outside = fixture.support.appending(path: "outside", directoryHint: .isDirectory)
        let linked = fixture.root.appending(path: "Attachments")
        let sentinel: URL
        if hasExpiredChat {
            let draft = askDraft("expired bytes")
            let chat = try await askChat(store, text: "expired", drafts: [(draft, "expired.txt")])
            try await store.trashConversation(id: chat.id, at: Date(timeIntervalSince1970: 1_700_000_000))
            let file = try #require(attachmentFiles(fixture).first)
            try FileManager.default.moveItem(at: linked, to: outside)
            sentinel = outside.appending(path: file)
        } else {
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            sentinel = try writeOrphan(in: outside)
        }
        await store.close()
        let bytes = try Data(contentsOf: sentinel)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)

        let reopened = fixture.store()
        try await reopened.open()
        #expect((try? Data(contentsOf: sentinel)) == bytes)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path) == outside.path)
        #expect(try await askCount(reopened, "ask_blob") == 0)
        await reopened.close()
    }

    @Test func sendRefusesARedirectedAttachmentDirectoryAndCanRetry() async throws {
        try await withAskStore { store, fixture in
            let outside = fixture.support.appending(path: "outside")
            let directory = fixture.root.appending(path: "Attachments")
            let sentinel = try writeFixtureSentinel(in: outside)
            let bytes = try Data(contentsOf: sentinel)
            try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: outside)
            let draft = askDraft("draft bytes")
            let thread = AskThread.start(
                text: "read this", attachments: [askRef(draft, "draft.txt")], lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)

            await #expect(throws: StoreError.fileSystem) {
                try await store.createConversation(firstVersion: version, attachments: [draft], at: askEpoch)
            }
            #expect(try await askCount(store, "ask_conversation") == 0)
            #expect(try await askCount(store, "ask_blob") == 0)
            #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == [sentinel.lastPathComponent])
            #expect(try Data(contentsOf: sentinel) == bytes)

            try FileManager.default.removeItem(at: directory)
            try await store.createConversation(firstVersion: version, attachments: [draft], at: askEpoch)
            #expect(try await store.blobData(hash: draft.hash) == Data("draft bytes".utf8))
            #expect(attachmentFiles(fixture).count == 1)
        }
    }

    @Test(arguments: [false, true])
    func failedDirectorySyncLeavesNoNewVersionOrBlob(failParent: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let gate = Mutex(false)
        let syncs = Mutex<[String]>([])
        let store = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: nil, includesAsk: true,
            beforeAskAttachmentDirectorySync: { fd in
                var descriptor = stat()
                var parent = stat()
                guard fstat(fd, &descriptor) == 0, lstat(fixture.root.path, &parent) == 0 else {
                    throw StoreError.fileSystem
                }
                let isParent = descriptor.st_dev == parent.st_dev && descriptor.st_ino == parent.st_ino
                syncs.withLock { $0.append(isParent ? "root" : "attachments") }
                if gate.withLock({ $0 }) && isParent == failParent {
                    #expect(attachmentFiles(fixture).count == (failParent ? 2 : 3))
                    throw StoreError.fileSystem
                }
            })
        try await store.open()
        let neighbor = askDraft("saved neighbor")
        if !failParent {
            try await askChat(store, text: "neighbor", drafts: [(neighbor, "neighbor.txt")])
        }
        let before = attachmentFiles(fixture)
        let drafts = [askDraft("new first"), askDraft("new second")]
        let thread = AskThread.start(
            text: "read both files", attachments: drafts.map { askRef($0, "draft.txt") },
            lookIn: askScope(), at: askEpoch)
        let version = try #require(thread.selectedPath().first)

        syncs.withLock { $0.removeAll() }
        gate.withLock { $0 = true }
        await #expect(throws: StoreError.fileSystem) {
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: drafts, at: askEpoch)
        }
        #expect(syncs.withLock { $0 } == (failParent ? ["attachments", "root"] : ["attachments"]))
        #expect(try await store.conversation(id: thread.id) == nil)
        #expect(try await askCount(store, "ask_version") == before.count)
        #expect(try await askCount(store, "ask_blob") == before.count)
        #expect(attachmentFiles(fixture) == before)
        if !failParent {
            #expect(try await store.blobData(hash: neighbor.hash) == Data("saved neighbor".utf8))
        }

        syncs.withLock { $0.removeAll() }
        gate.withLock { $0 = false }
        try await store.createConversation(id: thread.id, firstVersion: version, attachments: drafts, at: askEpoch)
        #expect(syncs.withLock { $0 } == ["attachments", "root"])
        #expect(try await store.conversation(id: thread.id)?.selectedPath().first?.attachments == version.attachments)
        #expect(attachmentFiles(fixture).count == before.count + drafts.count)
        await store.close()
        try await store.open()
        #expect(try await store.blobData(hash: drafts[0].hash) == Data("new first".utf8))
        #expect(try await store.blobData(hash: drafts[1].hash) == Data("new second".utf8))
        await store.close()
    }

    @Test(arguments: [false, true])
    func readRefusesARedirectedAttachment(redirectDirectory: Bool) async throws {
        try await withAskStore { store, fixture in
            let directory = fixture.root.appending(path: "Attachments")
            let outside = fixture.support.appending(path: "outside")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            let draft = askDraft("saved bytes")
            try await askChat(store, text: "read this", drafts: [(draft, "saved.txt")])
            let leaf = try #require(attachmentFiles(fixture).first)
            let original = redirectDirectory ? directory : directory.appending(path: leaf)
            let destination = outside.appending(path: original.lastPathComponent)
            try FileManager.default.moveItem(at: original, to: destination)
            let storedFile = redirectDirectory ? destination.appending(path: leaf) : destination
            let ciphertext = try Data(contentsOf: storedFile)
            try FileManager.default.createSymbolicLink(at: original, withDestinationURL: destination)

            await #expect(throws: StoreError.invalidAttachment) { try await store.blobData(hash: draft.hash) }
            #expect(try Data(contentsOf: storedFile) == ciphertext)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: original.path) == destination.path)

            try FileManager.default.removeItem(at: original)
            try FileManager.default.moveItem(at: destination, to: original)
            #expect(try await store.blobData(hash: draft.hash) == Data("saved bytes".utf8))
        }
    }

    private func writeFixtureSentinel(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let sentinel = directory.appending(path: "sentinel.txt")
        try Data("outside bytes".utf8).write(to: sentinel)
        return sentinel
    }

    private func writeOrphan(in directory: URL) throws -> URL {
        let id = UUID()
        let url = directory.appending(path: "\(id.uuidString.lowercased()).haloatt")
        try AttachmentFile.write(
            from: .data(Data("orphan".utf8)), to: url, fileID: id,
            fileKey: SymmetricKey(size: .bits256))
        return url
    }

    @Test func markInterruptedRepliesStopsEveryUnfinishedReply() async throws {
        try await withAskStore { store, _ in
            var replies: [String] = []
            for text in ["one", "two"] {
                let thread = AskThread.start(text: text, lookIn: askScope(), at: askEpoch)
                let version = try #require(thread.selectedPath().first)
                try await store.createConversation(firstVersion: version, attachments: [], at: askEpoch)
                let reply = try await store.beginReply(versionID: version.id, at: askEpoch)
                try await store.updateReplyText(id: reply, text: "partial \(text)")
                replies.append(reply)
            }
            try await askChat(store, text: "finished")
            #expect(try await store.markInterruptedReplies(at: askEpoch.addingTimeInterval(5)) == 2)
            let states = try await store.withDatabase { db in
                try Row.fetchAll(db, sql: "SELECT state, text, failure FROM ask_reply ORDER BY text").map {
                    [$0["state"], $0["text"], $0["failure"]] as [String?]
                }
            }
            #expect(
                states == [
                    ["done", "answer", nil], ["stopped", "partial one", "interrupted"],
                    ["stopped", "partial two", "interrupted"],
                ])
            #expect(try await store.markInterruptedReplies(at: askEpoch) == 0)
        }
    }

    @Test func aBranchSharesContentAndLeavesTheSourceChatUnchanged() async throws {
        try await withAskStore { store, fixture in
            let file = askDraft("shared")
            var thread = try await askChat(store, text: "start here", drafts: [(file, "shared.txt")])
            let first = try #require(thread.selectedPath().first)
            let follow = thread.append(text: "and then", lookIn: askScope(), at: askEpoch.addingTimeInterval(30))
            try await store.appendTurn(
                conversationID: thread.id, parentVersionID: first.id, version: follow, attachments: [])
            try await askAnswer(store, versionID: follow.id, text: "follow answer")
            let reply = try #require(try await store.replyDetails(conversationID: thread.id)[first.id])
            #expect(reply.durationMilliseconds == 1_200)
            thread = try #require(try await store.conversation(id: thread.id))
            let before = thread

            let branch = try await store.branchConversation(
                throughVersionID: first.id, at: askEpoch.addingTimeInterval(60))
            let copy = try #require(try await store.conversation(id: branch))
            #expect(copy.title == "start here")
            #expect(copy.selectedPath().map(\.text) == ["start here"])
            #expect(copy.selectedPath().first?.reply?.text == "answer")
            #expect(copy.selectedPath().first?.attachments == first.attachments)
            #expect(copy.selectedPath().first?.id != first.id)
            #expect(try await store.conversation(id: thread.id) == before)
            #expect(try await askCount(store, "ask_blob") == 1)
            #expect(attachmentFiles(fixture).count == 1)
            await #expect(throws: StoreError.invalidChat) {
                try await store.branchConversation(throughVersionID: "missing", at: askEpoch)
            }
        }
    }

    @Test(arguments: [AskReplyState.waiting, .writing])
    func branchingAnActiveReplyStoresAStoppedSnapshot(state: AskReplyState) async throws {
        try await withAskStore { store, _ in
            let thread = AskThread.start(text: "question", lookIn: askScope(), at: askEpoch)
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: askEpoch)
            let replyID = try await store.beginReply(versionID: version.id, at: askEpoch)
            let text = state == .writing ? "partial answer" : ""
            if state == .writing { try await store.updateReplyText(id: replyID, text: text) }
            let before = try await store.conversation(id: thread.id)
            let branchTime = askEpoch.addingTimeInterval(10)

            let branch = try await store.branchConversation(throughVersionID: version.id, at: branchTime)
            let copied = try #require(try await store.conversation(id: branch)?.selectedPath().first?.reply)
            #expect(copied.id != replyID)
            #expect(copied.state == .stopped)
            #expect(copied.text == text)
            #expect(copied.finishedAt == branchTime)
            #expect(try await store.conversation(id: thread.id) == before)

            #expect(try await store.markInterruptedReplies(at: branchTime.addingTimeInterval(30)) == 1)
            let details = try await store.replyDetails(conversationID: branch)
            let snapshot = try #require(details.values.first)
            #expect(snapshot.failure == nil)
            #expect(try await store.conversation(id: branch)?.selectedPath().first?.reply == copied)
        }
    }

    @Test func turnsHangOffTheVersionTheyFollow() async throws {
        try await withAskStore { store, _ in
            var thread = try await askChat(store, text: "first")
            let a = try #require(thread.selectedPath().first)
            let bEdit = thread.edit(versionID: a.id, text: "first, edited", at: askEpoch)
            let b = try #require(bEdit)
            try await store.addVersion(turnID: b.turnID, version: b, attachments: [], select: true)
            let later = thread.append(text: "after b", lookIn: askScope(), at: askEpoch)
            try await store.appendTurn(
                conversationID: thread.id, parentVersionID: b.id, version: later, attachments: [])
            thread = try #require(try await store.conversation(id: thread.id))
            #expect(thread.selectedPath().map(\.text) == ["first, edited", "after b"])
            try await store.selectVersion(id: a.id)
            thread = try #require(try await store.conversation(id: thread.id))
            #expect(thread.selectedPath().map(\.text) == ["first"])
            // A version already followed by a turn takes no second one.
            let again = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: "twice", sentAt: askEpoch, lookIn: askScope())
            await #expect(throws: StoreError.invalidChat) {
                try await store.appendTurn(
                    conversationID: thread.id, parentVersionID: b.id, version: again, attachments: [])
            }
        }
    }

    @Test func openingAChatRejectsAnInvalidCreationTimestamp() async throws {
        try await withAskStore { store, _ in
            let chat = try await askChat(store, text: "question")
            #expect(try await store.conversation(id: chat.id)?.createdAt == askEpoch)

            try await store.withWrite { db in
                try db.execute(
                    sql: "UPDATE ask_conversation SET created_at = ? WHERE id = ?",
                    arguments: ["not a date", chat.id])
            }

            await #expect(throws: StoreError.invalidChat) {
                try await store.conversation(id: chat.id)
            }
        }
    }

    @Test func recentChatsListActivityAndTheLatestReplyState() async throws {
        try await withAskStore { store, _ in
            let old = try await askChat(store, text: "old", at: askEpoch)
            let thread = AskThread.start(text: "new", lookIn: askScope(), at: askEpoch.addingTimeInterval(100))
            let version = try #require(thread.selectedPath().first)
            try await store.createConversation(
                id: thread.id, firstVersion: version, attachments: [], at: askEpoch.addingTimeInterval(100))
            let reply = try await store.beginReply(versionID: version.id, at: askEpoch.addingTimeInterval(100))
            try await store.updateReplyText(id: reply, text: "so far")
            let rows = try await store.recentConversations(limit: 10)
            #expect(rows.map(\.id) == [thread.id, old.id])
            #expect(rows.map(\.latestState) == [.writing, .done])
            #expect(rows.last?.lastModelID == "mlx-community/Qwen3.5-9B-4bit")
            let page = try await store.allConversations(before: rows[0], limit: 10)
            #expect(page.map(\.id) == [old.id])
        }
    }

    @Test func storageBytesCountRowsAndFiles() async throws {
        try await withAskStore { store, fixture in
            #expect(try await store.askStorageBytes() == 0)
            let big = AskDraftAttachment(data: Data(repeating: 3, count: 200_000), kind: "other")
            try await askChat(store, text: "size", drafts: [(big, "big.bin")])
            let file = fixture.root.appending(path: "Attachments/\(try #require(attachmentFiles(fixture).first))")
            let bytes = try await store.askStorageBytes()
            #expect(bytes > Int64(fileSize(file)))
            #expect(bytes < Int64(fileSize(file)) + 10_000)
        }
    }
}

// MARK: Steps (add-agent-tools D8)

extension AskStoreTests {
    @Test func aBranchedChatShowsTheCardAndItsUndoWorksOnce() async throws {
        try await withAskStore { store, _ in
            let (chat, version, reply) = try await runningReply(store, "Make a note called Test plan")
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let note = try await LocalStore.recordingStep(step) {
                try await store.createNote(title: "Test plan", body: "Boxes", author: .agent, at: askEpoch)
            }
            try await store.endStep(id: step.id)
            try await store.finishReply(
                id: reply, state: .done, text: "Created Test plan.", modelID: nil, durationMs: 1, sources: [],
                taint: .firstParty, at: askEpoch)
            let branch = try await store.branchConversation(throughVersionID: version, at: askEpoch + 60)
            let copy = try #require(try await store.replyDetails(conversationID: branch).values.first)
            let copied = try #require(copy.steps.first)
            #expect(copied.id != step.id && copied.turnID == step.id && copied.replyID == copy.replyID)
            #expect(copied.state == .applied && copied.itemID == note && copied.undoState == .available)
            #expect(copy.taint == .firstParty)

            #expect(try await store.undoStep(id: copied.id, at: askEpoch + 90).count == 1)
            #expect(try await store.undoStep(id: step.id, at: askEpoch + 120) == [])
            for id in [chat, branch] {
                #expect(
                    try await store.replyDetails(conversationID: id).values.first?.steps.first?.undoState == .undone)
            }
        }
    }

    @Test func aWaitingCardIsCopiedAsDeclinedAndARunningStepNotAtAll() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let (_, version, reply) = try await runningReply(store)
            try await store.saveStep(
                AskStepWrite(replyID: reply, tool: "add_to_note"), state: .proposed, itemKind: "note", itemID: note,
                arguments: #"{"item":1,"text":"Two"}"#, at: askEpoch)
            try await store.saveStep(AskStepWrite(replyID: reply, tool: "search_library"), state: .read, at: askEpoch)
            try await store.beginStep(AskStepWrite(replyID: reply, tool: "create_note"), at: askEpoch)
            let branch = try await store.branchConversation(throughVersionID: version, at: askEpoch + 60)
            let steps = try #require(try await store.replyDetails(conversationID: branch).values.first?.steps)
            #expect(steps.map(\.state) == [.declined, .read])
            #expect(steps.map(\.ordinal) == [1, 2] && steps.allSatisfy { $0.arguments == nil })
        }
    }

    @Test func deletingTheChatDeletesItsStepsAndKeepsTheNote() async throws {
        try await withAskStore { store, _ in
            let (chat, _, reply) = try await runningReply(store)
            let step = AskStepWrite(replyID: reply, tool: "create_note")
            try await store.beginStep(step, at: askEpoch)
            let note = try await LocalStore.recordingStep(step) {
                try await store.createNote(title: "Kept", body: "Boxes", author: .agent, at: askEpoch)
            }
            try await store.endStep(id: step.id)
            try await store.trashConversation(id: chat, at: askEpoch)
            try await store.deleteConversationNow(id: chat)
            #expect(try await askCount(store, "ask_step") == 0)
            #expect(try await store.noteBody(id: note) == "Boxes")
            #expect(try await changeSets(store).contains { $0.turn == step.id && $0.author == "agent" })
        }
    }

    /// An Undo made elsewhere, such as in the note's History, reaches the card through the chat's observation.
    @Test(.timeLimit(.minutes(1))) func anUndoElsewhereUpdatesTheCard() async throws {
        try await withAskStore { store, _ in
            let note = try await store.createNote(title: "Plan", body: "One", at: askEpoch)
            let (chat, _, reply) = try await runningReply(store)
            let step = AskStepWrite(replyID: reply, tool: "add_to_note")
            try await store.beginStep(step, itemKind: "note", itemID: note, at: askEpoch)
            let set = try await LocalStore.recordingStep(step) { try await add(store, "Two", to: note) }
            try await store.endStep(id: step.id)
            var snapshots = try await store.observeAskConversation(id: chat).makeAsyncIterator()
            let first = try await snapshots.next()
            #expect(first??.replies.values.first?.steps.first?.undoState == .available)
            try await store.undoChangeSet(id: set, at: askEpoch + 60)
            while let next = try await snapshots.next() {
                if next?.replies.values.first?.steps.first?.undoState == .undone { break }
            }
        }
    }
}
