import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Synchronization
import Testing

@testable import HaloPlatform

@MainActor
struct TextInserterTests {
    static let text = "Halo check: café 🚀."

    private let world = World()

    private func inserter(
        snapshotter: (any ClipboardSnapshotting)? = nil,
        pasteboard: (any PasteboardWriting)? = nil,
        scope: ControlScope = .full,
        trusted: Bool = true,
        pasteKey: CGKeyCode? = 9,
        inputMode: Bool = false,
        os: OperatingSystemVersion = OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0)
    ) -> TextInserter {
        TextInserter(
            accessibility: world,
            pasteboard: pasteboard ?? FakePasteboard(world: world),
            snapshotter: snapshotter ?? FakeSnapshotter(world: world),
            poster: world.makePoster(),
            clock: world.clock,
            scope: { scope },
            trusted: { _ in trusted },
            pasteKey: { pasteKey },
            inputMode: { inputMode },
            osVersion: os)
    }

    private var chordDowns: Int { world.snapshot.events.filter { $0.down && $0.keyCode == 9 }.count }

    // MARK: AX write

    @Test func axWriteVerifiesWithoutThePasteboard() async {
        let snapshotter = FakeSnapshotter(world: world)
        let result = await inserter(snapshotter: snapshotter).insert(Self.text, into: fakeTarget(.native))
        #expect(result.route.code == "axWrite")
        #expect(result.verify == .verified)
        #expect(result.restore == .none)
        #expect(result.outcome == .inserted(.verified))
        #expect(world.snapshot.clip == .user)
        #expect(world.snapshot.changeCount == 10)
        #expect(world.snapshot.events.isEmpty)
        #expect(snapshotter.startCount == 0)
        #expect(world.snapshot.value.value == "Hi " + Self.text)
    }

    @Test func consecutiveVerifiedFieldsOnlyReuseTheCurrentGroup() async throws {
        let writer = inserter()
        var groups = DictationFieldGroups()
        var target = fakeTarget(.native)
        let field = try #require(target.element)
        let first = await writer.insert(Self.text, into: target)
        let group = groups.record(first.confirmedField, session: 1)
        try #require(group != nil)
        let second = await writer.insert(Self.text, into: target)
        #expect(groups.record(second.confirmedField, session: 2) == group)

        var other = field
        other.token = ElementToken(rawValue: 3)
        target.focus = .focused(other)
        let moved = await writer.insert(Self.text, into: target)
        let otherGroup = groups.record(moved.confirmedField, session: 3)
        try #require(otherGroup != nil)
        #expect(otherGroup != group)
        target.focus = .focused(field)
        let back = await writer.insert(Self.text, into: target)
        let later = groups.record(back.confirmedField, session: 4)
        try #require(later != nil)
        #expect(later != group)
        target.app.pid += 1
        let relaunched = await writer.insert(Self.text, into: target)
        let newProcess = groups.record(relaunched.confirmedField, session: 5)
        try #require(newProcess != nil)
        #expect(newProcess != later)
        #expect(groups.record(nil, session: 6) == nil)
        let afterBreak = groups.record(relaunched.confirmedField, session: 7)
        try #require(afterBreak != nil)
        #expect(afterBreak != newProcess)
    }

    @Test func evictedFieldStartsANewGroupAndAnUnverifiedWriteBreaksIt() async throws {
        var cache = ElementTokens<String>(limit: 1, equal: ==)
        var target = fakeTarget(.native)
        var element = try #require(target.element)
        element.token = cache.token(for: "first")
        target.focus = .focused(element)
        let writer = inserter()
        var groups = DictationFieldGroups()
        let first = await writer.insert(Self.text, into: target)
        let group = groups.record(first.confirmedField, session: 1)
        try #require(group != nil)

        _ = cache.token(for: "another")
        element.token = cache.token(for: "first")
        target.focus = .focused(element)
        let replaced = await writer.insert(Self.text, into: target)
        let replacementGroup = groups.record(replaced.confirmedField, session: 2)
        try #require(replacementGroup != nil)
        #expect(replacementGroup != group)
        world.update { $0.writeLanding = .wrong }
        let unmatched = await writer.insert(Self.text, into: target)
        #expect(unmatched.outcome == .inserted(.unverified))
        #expect(groups.record(unmatched.confirmedField, session: 3) == nil)
        #expect(groups.record(replaced.confirmedField, session: 4) != replacementGroup)
    }

    @Test func lateCompletionCannotBridgeACancellationOrReplaceANewerGroup() async throws {
        let result = await inserter().insert(Self.text, into: fakeTarget(.native))
        let field = try #require(result.confirmedField)
        var groups = DictationFieldGroups()
        let first = groups.record(field, session: 1)
        #expect(groups.record(nil, session: 3) == nil)
        let late = groups.record(field, session: 2)
        let next = groups.record(field, session: 4)
        #expect(first != late)
        #expect(late != next)
        #expect(first != next)
        #expect(groups.record(field, session: 5) == next)

        let skipped = groups.record(field, session: 7)
        #expect(skipped != next)
        #expect(groups.record(nil, session: 6) == nil)
        #expect(groups.record(field, session: 8) == skipped)
    }

    @Test func deliveryVerificationAloneDoesNotProveAnEditableField() async {
        let writer = inserter()
        for target in [fakeTarget(.web), fakeTarget(.terminal), fakeTarget(.native, secure: true)] {
            let result = await writer.insert(Self.text, into: target)
            #expect(result.confirmedField == nil)
        }
        world.update { $0.writeLanding = .wrong }
        // The AX delivery rule accepts length growth. The field proof needs the actual inserted text.
        let weak = await writer.insert("xy", into: fakeTarget(.native))
        #expect(weak.outcome == .inserted(.verified))
        #expect(weak.confirmedField == nil)
        let cancelled = await writer.insert(Self.text, into: fakeTarget(.native), proceed: { false })
        #expect(cancelled.confirmedField == nil)
    }

    #if DEBUG
        enum ScratchFocusChange: CaseIterable {
            case anotherTextEditDocument, noDocument, nonFileURL, replacedInode, finalFocusChanged
        }

        @Test(arguments: ScratchFocusChange.allCases)
        func rejectsUnownedScratchWrite(change: ScratchFocusChange) async throws {
            let fixture = try ScratchFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let target = Self.textEditTarget()
            var focused: String? = fixture.scratch.absoluteString
            if change == .noDocument { focused = nil }
            if change == .nonFileURL { focused = "https://example.invalid/scratch.txt" }
            var baselineReads = 0
            var observations = 0

            let result = await inserter().insertInScratch(Self.text, target: target) { token in
                #expect(token == target.element?.token)
                return fixture.document.writeIfFocused {
                    observations += 1
                    return focused
                } readBack: {
                    baselineReads += 1
                    // The captured editable element is already being read. TextEdit keeps its PID.
                    if change == .anotherTextEditDocument { focused = fixture.other.absoluteString }
                    if change == .replacedInode {
                        #expect(rename(fixture.replacement.path, fixture.scratch.path) == 0)
                    }
                    return world.snapshot.value
                } stillFocused: {
                    #expect(observations == 2)
                    return change != .finalFocusChanged
                } write: {
                    world.update { $0.axWrites += 1 }
                    return true
                }
            }

            guard case .wrongTarget = result else {
                Issue.record("Expected refusal")
                return
            }
            #expect(baselineReads == (change == .noDocument || change == .nonFileURL ? 0 : 1))
            #expect(world.snapshot.axWrites == 0)
            #expect(world.snapshot.value.value == "Hi ")
            #expect(world.snapshot.events.isEmpty)
            #expect(world.snapshot.clip == .user)
            #expect(try String(contentsOf: fixture.other, encoding: .utf8) == "Other TextEdit document")
        }

        @Test func verifiesOnlyAnOwnedScratchAXWrite() async throws {
            let fixture = try ScratchFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let result = await inserter().insertInScratch(Self.text, target: Self.textEditTarget()) { _ in
                fixture.document.writeIfFocused {
                    fixture.scratch.absoluteString
                } readBack: {
                    world.snapshot.value
                } stillFocused: {
                    true
                } write: {
                    world.update { state in
                        state.axWrites += 1
                        state.value = TextState(value: "Hi " + Self.text, caret: 3 + Self.text.utf16.count)
                    }
                    return true
                }
            }

            guard case .completed(let insertion) = result else {
                Issue.record("Expected insertion")
                return
            }
            #expect(insertion.route.code == "axWrite")
            #expect(insertion.outcome == .inserted(.verified))
            #expect(insertion.verifiedAt != nil)
            #expect(world.snapshot.axWrites == 1)
            #expect(world.snapshot.events.isEmpty)
            #expect(world.snapshot.clip == .user)
        }

        @Test(arguments: [false, true])
        func guardedAXRejectionOrNoOpDoesNotFallBack(setterReturnsSuccess: Bool) async throws {
            let fixture = try ScratchFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let result = await inserter().insertInScratch(Self.text, target: Self.textEditTarget()) { _ in
                fixture.document.writeIfFocused {
                    fixture.scratch.absoluteString
                } readBack: {
                    world.snapshot.value
                } stillFocused: {
                    true
                } write: {
                    world.update { $0.axWrites += 1 }
                    return setterReturnsSuccess
                }
            }

            guard case .failed = result else {
                Issue.record("Expected a failed write")
                return
            }
            #expect(world.snapshot.axWrites == 1)
            #expect(world.snapshot.value.value == "Hi ")
            #expect(world.snapshot.events.isEmpty)
            #expect(world.snapshot.clip == .user)
        }

        @Test func scratchAdmissionRefusalOnlyUpdatesReservedMarker() throws {
            let fixture = try ScratchFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let transcript = fixture.root.appending(path: "test.wav.txt")
            let legacy = fixture.root.appending(path: "test.wav.refused")
            let marker = fixture.root.appending(path: "refusal.random")
            try Data("Prior transcript".utf8).write(to: transcript)
            try Data("Legacy refusal".utf8).write(to: legacy)
            try Data().write(to: marker, options: .withoutOverwriting)
            let identity = try ScratchFixture.identity(of: marker)
            let refusal = try #require(
                DebugScratchRefusal(
                    path: marker.path, identity: identity, scratchPath: fixture.scratch.path,
                    directoryIdentity: fixture.directoryIdentity))
            #expect(
                DebugScratchRefusal(
                    path: marker.path, identity: identity, scratchPath: fixture.other.path,
                    directoryIdentity: fixture.directoryIdentity) == nil)

            #expect(try refusal.report())
            #expect(try String(contentsOf: marker, encoding: .utf8) == "wrongTarget\n")
            #expect(try String(contentsOf: transcript, encoding: .utf8) == "Prior transcript")
            #expect(try String(contentsOf: legacy, encoding: .utf8) == "Legacy refusal")

            #expect(rename(fixture.replacement.path, marker.path) == 0)
            #expect(try !refusal.report())
            #expect(try String(contentsOf: marker, encoding: .utf8) == "Replacement document")
        }

        private static func textEditTarget() -> InsertionTarget {
            var target = fakeTarget(.native)
            target.app.bundleID = "com.apple.TextEdit"
            return target
        }

        private struct ScratchFixture {
            let root: URL
            let scratch: URL
            let other: URL
            let replacement: URL
            let directoryIdentity: String
            let document: DebugScratchDocument

            init() throws {
                let files = FileManager.default
                root = files.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
                scratch = root.appending(path: "scratch space.txt")
                other = root.appending(path: "other/scratch space.txt")
                replacement = root.appending(path: "replacement.txt")
                try files.createDirectory(
                    at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                do {
                    try files.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: false)
                    try Data("Scratch document".utf8).write(to: scratch)
                    try Data("Other TextEdit document".utf8).write(to: other)
                    try Data("Replacement document".utf8).write(to: replacement)
                    directoryIdentity = try Self.identity(of: root)
                    let fileIdentity = try Self.identity(of: scratch)
                    document = try #require(
                        DebugScratchDocument(
                            path: scratch.path, identity: fileIdentity, directoryIdentity: directoryIdentity))
                } catch {
                    try? files.removeItem(at: root)
                    throw error
                }
            }

            static func identity(of url: URL) throws -> String {
                var info = stat()
                try #require(lstat(url.path, &info) == 0)
                return "\(info.st_dev):\(info.st_ino)"
            }
        }
    #endif

    @Test func axUnchangedPastesOnce() async {
        world.update { $0.writeLanding = .ignores }
        let result = await inserter().insert(Self.text, into: fakeTarget(.native))
        #expect(world.snapshot.axWrites == 1)
        #expect(chordDowns == 1)
        #expect(result.route == .paste(keyCode: 9))
        #expect(result.verify == .verified)
        #expect(result.restore == .restored)
    }

    @Test func unchangedFieldThatAlreadyEndsWithTheTextIsNotVerified() async {
        world.update {
            $0.value = TextState(value: "Hi " + Self.text, caret: nil)
            $0.writeLanding = .ignores
        }
        let result = await inserter().insert(Self.text, into: fakeTarget(.native))
        #expect(world.snapshot.axWrites == 1)
        #expect(result.route == .paste(keyCode: 9))
    }

    @Test func unchangedPasteDoesNotRestoreThePreviousClipboard() async {
        world.update {
            $0.value = TextState(value: Self.text, caret: nil)
            $0.keyLanding = .ignores
        }
        let result = await inserter().insert(Self.text, into: fakeTarget(.web))
        #expect(result.verify == .failed)
        #expect(result.restore == .kept)
        #expect(world.snapshot.restores == 0)
        #expect(world.snapshot.clip != .restored)
    }

    @Test func escDuringTheAxWriteLeavesTheFieldUnchanged() async {
        let allowed = Mutex(true)
        world.holdWrites()
        let insertion = Task {
            await inserter().insert(Self.text, into: fakeTarget(.native), proceed: { allowed.withLock { $0 } })
        }
        #expect(await eventually { world.writesWaiting == 1 })
        allowed.withLock { $0 = false }
        world.releaseWrites()
        let result = await insertion.value
        #expect(result.outcome == .cancelled)
        #expect(world.snapshot.axWrites == 0)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.clip == .user)
        #expect(world.snapshot.value.value == "Hi ")
    }

    @Test func escDuringThePasteWaitDoesNotWrite() async {
        let allowed = Mutex(true)
        world.setModifierPoll { allowed.withLock { $0 = false } }
        world.update { $0.heldPolls = 1 }
        var landed: [DictationOutcome] = []
        let result = await inserter().insert(
            Self.text, into: fakeTarget(.web), onLanded: { landed.append($0) },
            proceed: { allowed.withLock { $0 } })
        #expect(result.outcome == .cancelled)
        #expect(landed.isEmpty)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.clip == .user)
        #expect(world.snapshot.axWrites == 0)
        #expect(world.snapshot.value.value == "Hi ")
    }

    @Test func aPasteChordAlreadyAwaitedDoesNotPostWhenCancelled() async {
        let posted = await world.makePoster().postPaste(keyCode: 9, to: 1, proceed: { false })
        #expect(posted == false)
        #expect(world.snapshot.events.isEmpty)
    }

    /// Esc while the snapshot read is still unfinished resumes it with nil. The paste must not
    /// run, and the previous clipboard stays where it is.
    @Test func escWhileTheSnapshotIsUnreadLeavesTheClipboard() async {
        let snapshotter = FakeSnapshotter(world: world, mode: .slow)
        defer { snapshotter.release() }
        let pending = snapshotter.start()
        pending.cancel()
        var landed: [DictationOutcome] = []
        let result = await inserter(snapshotter: snapshotter).insert(
            Self.text, into: fakeTarget(.web), snapshot: pending, onLanded: { landed.append($0) },
            proceed: { false })
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .none)
        #expect(landed.isEmpty)
        #expect(pending.isCancelled)
        #expect(world.snapshot.clip == .user)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.restores == 0)
        #expect(world.snapshot.value.value == "Hi ")
    }

    /// The promise is written, then Esc wins on the poster queue before the chord. The previous
    /// clipboard comes back and nothing is posted.
    @Test func escAfterThePromiseRestoresThePreviousClipboard() async {
        let checks = Mutex(0)
        var landed: [DictationOutcome] = []
        let result = await inserter().insert(
            Self.text, into: fakeTarget(.web),
            onLanded: { landed.append($0) },
            proceed: {
                checks.withLock { count in
                    count += 1
                    // The three checks before writePromise still proceed. The chord's check does not.
                    return count < 4
                }
            })
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .restored)
        #expect(landed.isEmpty)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.clip == .restored)
        #expect(world.snapshot.restores == 1)
        #expect(world.snapshot.value.value == "Hi ")
    }

    @Test func axChangedButWrongIsUnverifiedWithoutPaste() async {
        world.update { $0.writeLanding = .wrong }
        let result = await inserter().insert(Self.text, into: fakeTarget(.native))
        #expect(result.route.code == "axWrite")
        #expect(result.verify == .unverified)
        #expect(result.outcome == .inserted(.unverified))
        #expect(world.snapshot.axWrites == 1)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.clip == .user)
    }

    // MARK: Paste and restore

    @Test(arguments: [false, true])
    func rejectedPromiseDoesNotPasteAndRestoresOnlyItsOwnChange(newerCopy: Bool) async throws {
        let store = RecordingPasteboard()
        defer { store.release() }
        try #require(store.pasteboard.setString("before", forType: .string))
        let pending = PendingSnapshot()
        pending.finish(
            ClipboardSnapshot(
                changeCount: store.changeCount,
                items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("before".utf8))]]))
        store.rejectNextWrite = {
            if newerCopy {
                _ = store.pasteboard.clearContents()
                _ = store.pasteboard.setString("newer", forType: .string)
            }
        }
        let writer = PasteboardWriter(pasteboard: store, sourceBundleID: "test.halo")
        var landed: [DictationOutcome] = []
        let result = await inserter(pasteboard: writer).insert(
            Self.text, into: fakeTarget(.web), snapshot: pending, onLanded: { landed.append($0) })

        #expect(store.options == [.currentHostOnly])
        #expect(store.rejectNextWrite == nil)
        #expect(world.snapshot.events.isEmpty)
        #expect(result.dispatchedAt == nil)
        #expect(result.verify == .none)
        #expect(!result.receipt)
        #expect(result.outcome == .failed(.notInserted(.pasteboardRejected, appName: "Notes")))
        #expect(landed == [result.outcome])
        #expect(result.restore == (newerCopy ? .skippedChanged : .restored))
        #expect(store.pasteboard.string(forType: .string) == (newerCopy ? "newer" : "before"))
    }

    @Test func rejectedPromiseDoesNotReadTheClipboardUnderAskPolicy() async {
        let store = RecordingPasteboard()
        defer { store.release() }
        store.accessBehavior = .ask
        store.rejectNextWrite = {}
        let snapshotter = FakeSnapshotter(world: world)
        let pending = PendingSnapshot()
        let result = await inserter(
            snapshotter: snapshotter, pasteboard: PasteboardWriter(pasteboard: store, sourceBundleID: "test.halo"),
            os: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ).insert(Self.text, into: fakeTarget(.web), snapshot: pending)

        #expect(world.snapshot.events.isEmpty)
        #expect(snapshotter.startCount == 0)
        #expect(pending.isCancelled)
        #expect(result.restore == .skippedPolicy)
        #expect(store.clears == 0)
    }

    @Test func verifiedPasteRestoresAtOnce() async {
        let result = await inserter().insert(Self.text, into: fakeTarget(.web))
        #expect(result.route == .paste(keyCode: 9))
        #expect(result.verify == .verified)
        #expect(result.restore == .restored)
        #expect(result.receipt)
        #expect(world.snapshot.restoredAt == result.verifiedAt)
        #expect(world.snapshot.clip == .restored)
        #expect(world.snapshot.targetGot == .promise(Self.text))
    }

    @Test(arguments: [true, false])
    func policyChangedDuringARejectedWritePreventsRestoring(promise: Bool) async throws {
        let store = RecordingPasteboard()
        defer { store.release() }
        store.accessBehavior = .alwaysAllow
        try #require(store.pasteboard.setString("before", forType: .string))
        let pending = PendingSnapshot()
        pending.finish(
            ClipboardSnapshot(
                changeCount: store.changeCount,
                items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("before".utf8))]]))
        store.rejectNextWrite = { store.accessBehavior = .ask }

        let result = await inserter(
            pasteboard: PasteboardWriter(pasteboard: store, sourceBundleID: "test.halo"),
            scope: promise ? .full : .notGranted,
            os: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ).insert(Self.text, into: fakeTarget(.web), snapshot: pending)

        #expect(result.restore == .skippedPolicy)
        #expect(result.outcome == .failed(.notInserted(.pasteboardRejected, appName: "Notes")))
        #expect(store.clears == 0)
        #expect(world.snapshot.events.isEmpty)
    }

    @Test func policyChangedAfterDispatchPreventsRestoring() async {
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .alwaysAllow
        let result = await inserter(
            pasteboard: pasteboard, os: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ).insert(Self.text, into: fakeTarget(.web), onLanded: { _ in pasteboard.accessBehavior = .ask })

        #expect(result.verify == .verified)
        #expect(result.restore == .skippedPolicy)
        // Halo had read the clipboard, so the change is reported; the dictated words stay, as before.
        #expect(result.clipboardNotRestored)
        #expect(world.snapshot.restores == 0)
        #expect(world.snapshot.clip == .promise(Self.text))
    }

    @Test func unverifiedRestoresAfterOneSecond() async throws {
        world.update { $0.readable = false }
        var landed: [DictationOutcome] = []
        var restoresAtLanding = -1
        let result = await inserter().insert(Self.text, into: fakeTarget(.web)) { outcome in
            landed.append(outcome)
            restoresAtLanding = world.snapshot.restores
        }
        #expect(result.verify == .unverified)
        #expect(result.restore == .restored)
        #expect(landed == [.inserted(.unverified)])
        #expect(restoresAtLanding == 0)
        let dispatched = try #require(result.dispatchedAt)
        let restored = try #require(world.snapshot.restoredAt)
        #expect(restored - dispatched >= .seconds(1))
    }

    @Test func failedPasteNeverRestoresAndCopies() async {
        world.update { $0.keyLanding = .ignores }
        let result = await inserter().insert(Self.text, into: fakeTarget(.web))
        #expect(result.verify == .failed)
        #expect(result.restore == .kept)
        #expect(result.outcome == .failed(.copiedInstead(.couldNotType, appName: "Notes")))
        #expect(world.snapshot.restores == 0)
        #expect(world.snapshot.clip == .promise(Self.text))
    }

    // MARK: Borrowed clipboard (a voice command's Undo, add-voice-commands audit B3)

    /// A verified paste of borrowed text gives the clipboard back at once, as any paste does.
    @Test func borrowedTextPastesAndGivesTheClipboardBack() async {
        let result = await inserter().insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .inserted(.verified))
        #expect(result.restore == .restored)
        #expect(world.snapshot.clip == .restored)
    }

    /// A paste the read-back cannot confirm never leaves borrowed text on the clipboard: it is read once more a
    /// second after the chord, then the clipboard is put back whatever the field shows.
    @Test func anUnconfirmedBorrowedPasteNeverStaysOnTheClipboard() async throws {
        world.update { $0.keyLanding = .ignores }
        let result = await inserter().insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(result.verify == .failed)
        #expect(result.restore == .restored)
        #expect(world.snapshot.clip == .restored)
        #expect(world.snapshot.value.value == "Hi ")
        let dispatched = try #require(result.dispatchedAt)
        let restored = try #require(world.snapshot.restoredAt)
        #expect(restored - dispatched >= TextInserter.unverifiedRestoreDelay)
    }

    /// A slow app that takes the paste after the read-back window: the second read sees it (audit note 2).
    @Test func aBorrowedPasteThatLandsLateIsSeenByTheSecondRead() async {
        world.update { $0.keyLanding = .late(.milliseconds(500)) }
        let result = await inserter().insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .inserted(.verified))
        #expect(result.restore == .restored)
        #expect(world.snapshot.clip == .restored)
        #expect(world.snapshot.value.value == "Hi " + Self.text)
    }

    /// Without a snapshot to put back (the macOS 27 Ask policy), borrowed text is not pasted at all.
    @Test func borrowedTextIsNotPastedWhenTheClipboardCannotBeGivenBack() async {
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .ask
        let result = await inserter(
            pasteboard: pasteboard, os: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ).insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(world.snapshot.clip == .user)
        #expect(world.snapshot.events.isEmpty)
    }

    /// The clipboard privacy setting changes after Halo read the clipboard: it cannot be put back, so the borrowed
    /// text is cleared from it, and the result says the clipboard was not restored (the lead's clipboard note).
    @Test func aSettingChangedAfterABorrowedPasteClearsTheBorrowedText() async {
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .alwaysAllow
        let result = await inserter(
            pasteboard: pasteboard, os: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ).insert(
            Self.text, into: fakeTarget(.web), onLanded: { _ in pasteboard.accessBehavior = .ask },
            returnsClipboard: true)
        #expect(result.outcome == .inserted(.verified))
        #expect(result.restore == .skippedPolicy)
        #expect(result.clipboardNotRestored)
        #expect(world.snapshot.clip == .cleared)
    }

    /// The pasteboard refuses the restore after an unconfirmed borrowed paste: nothing of Halo's stays, and the result
    /// says the clipboard was not restored.
    @Test func aRefusedRestoreAfterABorrowedPasteIsReported() async {
        world.update { $0.keyLanding = .ignores }
        let pasteboard = FakePasteboard(world: world)
        pasteboard.rejectsRestore = true
        let result = await inserter(pasteboard: pasteboard).insert(
            Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .rejected)
        #expect(result.clipboardNotRestored)
        #expect(world.snapshot.clip == .cleared)
        #expect(world.snapshot.restores == 1)
    }

    /// Something copied after Halo's paste is the person's: it is neither restored over nor cleared, and nothing is
    /// reported, because the clipboard holds what they chose.
    @Test func aCopyAfterABorrowedPasteIsLeftAlone() async {
        let pasteboard = FakePasteboard(world: world)
        let result = await inserter(pasteboard: pasteboard).insert(
            Self.text, into: fakeTarget(.web),
            onLanded: { _ in _ = pasteboard.writePlain("mine", markers: false, dictated: false) },
            returnsClipboard: true)
        #expect(result.restore == .skippedChanged)
        #expect(!result.clipboardNotRestored)
        #expect(world.snapshot.clip == .plain("mine"))
        #expect(world.snapshot.restores == 0)
    }

    /// The macOS 27 setting does not let Halo read the clipboard: borrowed text is not pasted, and the restore code
    /// says why, so Undo's toast can name the setting (round 2, note 6).
    @Test func aBorrowRefusedByTheClipboardSettingSaysSo() async {
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .default
        let result = await inserter(
            pasteboard: pasteboard, os: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        ).insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .skippedPolicy)
        #expect(!result.clipboardNotRestored)
        #expect(world.snapshot.events.isEmpty)
    }

    /// A clipboard too large to copy also refuses the borrow, with its own code.
    @Test func aBorrowWithoutASnapshotSaysWhy() async {
        let result = await inserter(snapshotter: FakeSnapshotter(world: world, mode: .tooLarge)).insert(
            Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(result.restore == .skippedLarge)
        #expect(world.snapshot.events.isEmpty)
    }

    /// A slow app that shows typed text after the read-back window: borrowed text is read once more a second after the
    /// keys, as the paste does, so Undo is not reported failed while its text appears (round 2, note 8).
    @Test func aBorrowedTypedInsertionThatLandsLateIsSeenByTheSecondRead() async {
        world.update { $0.keyLanding = .late(.milliseconds(500)) }
        let result = await inserter(pasteKey: nil).insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.route == .typing)
        #expect(result.outcome == .inserted(.verified))
        #expect(world.snapshot.value.value == "Hi " + Self.text)
        #expect(world.snapshot.clip == .user)
    }

    /// Not borrowed, the same late typed text still fails at once and is copied, as before.
    @Test func anOrdinaryTypedInsertionHasNoSecondRead() async {
        world.update { $0.keyLanding = .late(.milliseconds(500)) }
        let result = await inserter(pasteKey: nil).insert(Self.text, into: fakeTarget(.web))
        #expect(result.outcome == .failed(.copiedInstead(.couldNotType, appName: "Notes")))
    }

    /// The store edition's paste leaves the text on the clipboard, so it never takes borrowed text (mutant T7).
    @Test func theStorePasteNeverTakesBorrowedText() async {
        let writer = TextInserter(
            accessibility: world, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(), clock: world.clock, scope: { .full }, trusted: { _ in true },
            pasteKey: { 9 }, inputMode: { false }, pasteGate: { _ in true })
        let result = await writer.insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(world.snapshot.clip == .user)
        #expect(world.snapshot.events.isEmpty)
    }

    /// Halo's own window with no text view of its own would copy the words, so it never takes borrowed text (mutant
    /// T8).
    @Test func halosOwnWindowNeverTakesBorrowedText() async {
        let own = OwnWindowText(pid: 4242) { nil }
        let writer = TextInserter(
            accessibility: world, pasteboard: FakePasteboard(world: world), snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(), clock: world.clock, scope: { .full }, trusted: { _ in true },
            pasteKey: { 9 }, inputMode: { false }, ownWindow: own)
        let result = await writer.insert(Self.text, into: fakeTarget(.native, pid: 4242), returnsClipboard: true)
        #expect(result.route == .ownWindow)
        #expect(result.outcome == .cancelled)
        #expect(world.snapshot.clip == .user)
        // Not borrowed, the same target gets a copy.
        let copied = await writer.insert(Self.text, into: fakeTarget(.native, pid: 4242))
        #expect(copied.outcome == .failed(.copiedInstead(.noTextField, appName: "Notes")))
    }

    /// A native app whose focused element cannot be read takes the AX write's fallback; the borrow goes with it
    /// (mutant T9).
    @Test func theAXWriteFallbackKeepsTheBorrow() async {
        let target = InsertionTarget(
            app: FrontmostApp(pid: 4242, bundleID: "com.example.notes", name: "Notes", bundleURL: nil),
            appClass: .native, focus: .unreadable)
        let result = await inserter(pasteKey: nil, inputMode: true).insert(
            Self.text, into: target, returnsClipboard: true)
        #expect(result.outcome == .cancelled)
        #expect(world.snapshot.clip == .user)
        let copied = await inserter(pasteKey: nil, inputMode: true).insert(Self.text, into: target)
        #expect(copied.outcome == .failed(.copiedInstead(.couldNotType, appName: "Notes")))
    }

    /// A route that would only copy, or a typed insertion that fails (which would copy), writes nothing to the
    /// clipboard for borrowed text.
    @Test func borrowedTextIsNeverCopiedInstead() async {
        // No paste key under an input mode: clipboard only.
        let onlyCopy = await inserter(pasteKey: nil, inputMode: true).insert(
            Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(onlyCopy.outcome == .cancelled)
        #expect(world.snapshot.clip == .user)
        // No paste key: typed, and the field ignores it.
        world.update { $0.keyLanding = .ignores }
        let typed = await inserter(pasteKey: nil).insert(Self.text, into: fakeTarget(.web), returnsClipboard: true)
        #expect(typed.route == .typing)
        #expect(typed.outcome == .cancelled)
        #expect(world.snapshot.clip == .user)
        // The same failures copy when the text is not borrowed.
        let copied = await inserter(pasteKey: nil, inputMode: true).insert(Self.text, into: fakeTarget(.web))
        #expect(copied.outcome == .failed(.copiedInstead(.couldNotType, appName: "Notes")))
        #expect(world.snapshot.clip != .user)
    }

    @Test func aCopyMeanwhileSkipsTheRestore() async {
        world.update {
            $0.readable = false
            $0.copyAtFirstRead = true
        }
        let result = await inserter().insert(Self.text, into: fakeTarget(.web))
        #expect(result.verify == .unverified)
        #expect(result.restore == .skippedChanged)
        #expect(world.snapshot.restores == 0)
        #expect(world.snapshot.clip == .userCopy)
    }

    @Test func aTargetReadingAfterTheChordGetsTheTranscript() async throws {
        let result = await inserter().insert(Self.text, into: fakeTarget(.web))
        let state = world.snapshot
        #expect(state.targetGot == .promise(Self.text))
        #expect(state.restoresWhenTargetRead == 0)
        let read = try #require(state.targetReadAt)
        let chord = try #require(state.chordAt)
        #expect(read - chord >= .milliseconds(5))
        #expect(result.restore == .restored)
    }

    @Test func clipboardPrivacyTakesNoSnapshot() async {
        let pasteboard = FakePasteboard(world: world)
        pasteboard.accessBehavior = .ask
        let snapshotter = FakeSnapshotter(world: world)
        let pending = PendingSnapshot()
        let result = await inserter(
            snapshotter: snapshotter, pasteboard: pasteboard,
            os: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ).insert(Self.text, into: fakeTarget(.web), snapshot: pending)
        #expect(snapshotter.startCount == 0)
        #expect(pending.isCancelled)
        #expect(result.restore == .skippedPolicy)
        // Halo never read it, so there is nothing to report.
        #expect(!result.clipboardNotRestored)
        #expect(world.snapshot.clip == .promise(Self.text))
    }

    @Test func aChangedClipboardIsSnapshottedAgain() async {
        let snapshotter = FakeSnapshotter(world: world)
        let pending = snapshotter.start()
        world.update { $0.changeCount += 1 }
        let result = await inserter(snapshotter: snapshotter).insert(
            Self.text, into: fakeTarget(.web), snapshot: pending)
        #expect(snapshotter.startCount == 2)
        #expect(result.restore == .restored)
    }

    /// The snapshot blocks its own queue for up to 5 s. Main-actor probes scheduled while it
    /// blocks must run within 10 ms; the fastest of 20 is checked, because other suites running
    /// in parallel also use the main actor.
    @Test func aSlowSnapshotNeverBlocksAndSkipsTheRestore() async throws {
        let snapshotter = FakeSnapshotter(world: world, mode: .slow)
        defer { snapshotter.release() }
        let pending = snapshotter.start()
        let inserter = inserter(snapshotter: snapshotter)
        let insertion = Task { await inserter.insert(Self.text, into: fakeTarget(.web), snapshot: pending) }
        var fastest = Duration.seconds(1)
        for _ in 0..<20 {
            let scheduled = ContinuousClock.now
            fastest = min(fastest, await Task { @MainActor in ContinuousClock.now - scheduled }.value)
        }
        let result = await insertion.value
        #expect(snapshotter.isBlocked)
        #expect(fastest < timingBudget(.milliseconds(10)))
        #expect(result.restore == .skippedLarge)
        #expect(result.verify == .verified)
        #expect(pending.isCancelled)
        let dispatched = try #require(result.dispatchedAt)
        #expect(dispatched <= timingBudget(.milliseconds(100)))
        #expect(world.snapshot.restores == 0)
    }

    @Test func aSnapshotOverTheLimitSkipsTheRestore() async {
        let result = await inserter(snapshotter: FakeSnapshotter(world: world, mode: .tooLarge))
            .insert(Self.text, into: fakeTarget(.web))
        #expect(result.verify == .verified)
        #expect(result.restore == .skippedLarge)
        #expect(world.snapshot.restores == 0)
    }

    @Test func theLiveSnapshotterDropsAClipboardOverItsLimit() async throws {
        let name = NSPasteboard.Name("halo-test-\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: name)
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(Data(count: 4096), forType: .tiff)
        // A real clock: a fake one would end the wait at once and leave the read running against the pasteboard
        // that `releaseGlobally()` then removes (an `NSPasteboard` type-cache crash under `make test`).
        let small = await ClipboardSnapshotter(name: name, limit: 1024).start()
            .value(within: waitLimit(.seconds(5)), clock: SystemInsertionClock())
        #expect(small == nil)
        let whole = try #require(
            await ClipboardSnapshotter(name: name).start().value(
                within: waitLimit(.seconds(5)), clock: SystemInsertionClock()))
        #expect(whole.changeCount == pasteboard.changeCount)
        let tiff = ClipboardSnapshot.Entry(type: NSPasteboard.PasteboardType.tiff.rawValue, data: Data(count: 4096))
        #expect(whole.items.flatMap { $0 }.contains(tiff))
    }

    // MARK: Routes that copy or refuse

    private enum DirectCopyFallback: CaseIterable {
        case typingOff, appNotAllowed, noTextField, noPasteKey, typingDidNotLand
    }

    private enum FallbackClipboard: CaseIterable {
        case matchingSnapshot, staleSnapshot, newerCopy, ask
    }

    @Test(arguments: FallbackClipboard.allCases)
    private func rejectedPlainFallbackRestoresOnlyItsOwnChange(_ clipboard: FallbackClipboard) async throws {
        let store = RecordingPasteboard()
        defer { store.release() }
        try #require(store.pasteboard.setString("before", forType: .string))
        let pending = PendingSnapshot()
        if clipboard != .ask {
            pending.finish(
                ClipboardSnapshot(
                    changeCount: store.changeCount,
                    items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("before".utf8))]]))
        }
        if clipboard == .staleSnapshot {
            _ = store.pasteboard.clearContents()
            try #require(store.pasteboard.setString("before write", forType: .string))
        }
        store.accessBehavior = clipboard == .ask ? .ask : .alwaysAllow
        store.rejectNextWrite = {
            if clipboard == .newerCopy {
                _ = store.pasteboard.clearContents()
                _ = store.pasteboard.setString("newer", forType: .string)
            }
        }
        let snapshotter = FakeSnapshotter(world: world)
        let result = await inserter(
            snapshotter: snapshotter, pasteboard: PasteboardWriter(pasteboard: store, sourceBundleID: "test.halo"),
            scope: .notGranted, os: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ).insert(Self.text, into: fakeTarget(.web), snapshot: pending)

        #expect(result.outcome == .failed(.notInserted(.pasteboardRejected, appName: "Notes")))
        #expect(store.options == [.currentHostOnly])
        #expect(store.rejectNextWrite == nil)
        #expect(world.snapshot.events.isEmpty)
        #expect(result.dispatchedAt == nil)
        #expect(snapshotter.startCount == 0)
        #expect(store.clears == (clipboard == .matchingSnapshot ? 1 : 0))
        switch clipboard {
        case .matchingSnapshot:
            #expect(result.restore == .restored)
            #expect(store.pasteboard.string(forType: .string) == "before")
        case .staleSnapshot:
            #expect(result.restore == .skippedChanged)
            #expect(store.pasteboard.string(forType: .string) == nil)
        case .newerCopy:
            #expect(result.restore == .skippedChanged)
            #expect(store.pasteboard.string(forType: .string) == "newer")
        case .ask:
            #expect(pending.isCancelled)
            #expect(result.restore == .skippedPolicy)
        }
    }

    @Test(arguments: DirectCopyFallback.allCases)
    private func rejectedPlainWriteDoesNotReportCopied(_ fallback: DirectCopyFallback) async {
        let store = RecordingPasteboard()
        defer { store.release() }
        store.rejectNextWrite = {}
        let writer = PasteboardWriter(pasteboard: store, sourceBundleID: "test.halo")
        let snapshotter = FakeSnapshotter(world: world)
        var target = fakeTarget(.web)
        let route: Route
        switch fallback {
        case .typingOff: route = .clipboardOnly(.typingOff)
        case .appNotAllowed: route = .clipboardOnly(.appNotAllowed)
        case .noTextField:
            target = InsertionTarget(app: target.app, appClass: .web, focus: .noFocusedElement)
            route = .clipboardOnly(.noTextField)
        case .noPasteKey:
            target = fakeTarget(.terminal)
            route = .clipboardOnly(.couldNotType)
        case .typingDidNotLand:
            world.update { $0.keyLanding = .ignores }
            route = .typing
        }
        var landed: [DictationOutcome] = []
        let result = await inserter(
            snapshotter: snapshotter, pasteboard: writer,
            scope: fallback == .typingOff ? .notGranted : (fallback == .appNotAllowed ? .chosenAppsOnly : .full),
            trusted: false, pasteKey: fallback == .noPasteKey || fallback == .typingDidNotLand ? nil : 9
        ).insert(Self.text, into: target, onLanded: { landed.append($0) })

        #expect(result.route == route)
        #expect(result.outcome == .failed(.notInserted(.pasteboardRejected, appName: "Notes")))
        #expect(landed == [result.outcome])
        #expect(result.restore == .skippedLarge)
        #expect(store.rejectNextWrite == nil)
        #expect(store.options == [.currentHostOnly])
        #expect(snapshotter.startCount == 0)
        #expect(chordDowns == 0)
        #expect(world.snapshot.events.isEmpty == (fallback != .typingDidNotLand))
        #expect(world.snapshot.value.value == "Hi ")
    }

    @Test func aSecureFieldIsRefusedWithoutAWrite() async {
        let result = await inserter().insert(Self.text, into: fakeTarget(.native, secure: true))
        #expect(result.route == .refused)
        #expect(result.outcome == .failed(.notInserted(.secureField, appName: "Notes")))
        #expect(world.snapshot.axWrites == 0)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.clip == .user)
    }

    @Test func anUntrustedChosenAppIsCopiedWithoutPosting() async {
        let result = await inserter(scope: .chosenAppsOnly, trusted: false).insert(Self.text, into: fakeTarget(.web))
        #expect(result.outcome == .failed(.copiedInstead(.appNotAllowed, appName: "Notes")))
        #expect(result.restore == .kept)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.clip == .plain(Self.text))
    }

    // MARK: Terminals, input modes and typing

    @Test func aTerminalGetsTheShapedTextByPasteOnly() async {
        world.update { $0.value = TextState(value: "% ", caret: nil) }
        let result = await inserter().insert("ls\nla\n", into: fakeTarget(.terminal))
        #expect(result.route == .paste(keyCode: 9))
        #expect(result.verify == .verified)
        #expect(world.snapshot.targetGot == .promise("ls la"))
        #expect(!world.snapshot.events.contains { $0.keyCode == 0 })
    }

    @Test func aTerminalWithoutAPasteKeyIsNeverTyped() async {
        let result = await inserter(pasteKey: nil).insert("ls\n", into: fakeTarget(.terminal))
        #expect(result.route == .clipboardOnly(.couldNotType))
        #expect(world.snapshot.events.isEmpty)
    }

    @Test func anInputModeIsNeverTyped() async {
        let result = await inserter(pasteKey: nil, inputMode: true).insert(Self.text, into: fakeTarget(.web))
        #expect(result.route == .clipboardOnly(.couldNotType))
        #expect(world.snapshot.events.isEmpty)
        let pasted = await inserter(inputMode: true).insert(Self.text, into: fakeTarget(.web))
        #expect(pasted.route == .paste(keyCode: 9))
    }

    @Test func heldModifiersDelayTheChord() async {
        world.update { $0.heldPolls = 3 }
        _ = await inserter().insert(Self.text, into: fakeTarget(.web))
        #expect(world.snapshot.flagCallsAtFirstPost == 4)
        #expect(chordDowns == 1)
    }

    @Test func withoutAPasteKeyTheTextIsTypedInChunks() async {
        let text = String(repeating: "a", count: 19) + "🚀" + String(repeating: "b", count: 30)
        let result = await inserter(pasteKey: nil).insert(text, into: fakeTarget(.web))
        #expect(result.route == .typing)
        #expect(result.verify == .verified)
        let downs = world.snapshot.events.filter(\.down)
        #expect(downs.allSatisfy { $0.keyCode == 0 && $0.unicode.count <= 20 && $0.flags == 0 })
        #expect(downs.map { String(decoding: $0.unicode, as: UTF16.self) }.joined() == text)
        #expect(world.snapshot.clip == .user)
    }

    @Test func theChordCarriesOnlyCommandAndTheMarker() async {
        _ = await inserter().insert(Self.text, into: fakeTarget(.web, pid: 777))
        let command = Int64(kVK_Command)
        let commandFlag = CGEventFlags.maskCommand.rawValue
        let events = world.snapshot.events
        #expect(events.map(\.down) == [true, true, false, false])
        #expect(events.map(\.keyCode) == [command, 9, 9, command])
        #expect(events.map(\.flags) == [commandFlag, commandFlag, commandFlag, 0])
        #expect(events.allSatisfy { $0.marker == TapFilter.marker && $0.pid == 777 })
    }

    // MARK: Pure parts

    @Test func chunksKeepSurrogatePairsWhole() {
        let chunks = UnicodeTyper.chunks(String(repeating: "x", count: 19) + "🚀🚀" + String(repeating: "y", count: 17))
        #expect(chunks.map(\.count) == [19, 20, 1])
        #expect(chunks.allSatisfy { $0.count <= 20 })
        #expect(UnicodeTyper.chunks("").isEmpty)
    }

    @Test func landedAtCaretMatchesTheTextBeforeTheCaret() {
        #expect(TextInserter.landedAtCaret(TextState(value: "Hi café end", caret: 7), text: "café"))
        #expect(!TextInserter.landedAtCaret(TextState(value: "Hi café end", caret: 11), text: "café"))
        #expect(TextInserter.landedAtCaret(TextState(value: "Hi café", caret: nil), text: "café"))
        #expect(!TextInserter.landedAtCaret(TextState(value: "é", caret: 1), text: "café"))
        #expect(TextInserter.terminalLanded(TextState(value: "% ls la\n", caret: nil), text: "ls la"))
        #expect(
            TextInserter.writeLanded(
                TextState(value: "Hi xyz", caret: 2), before: TextState(value: "Hi ", caret: 3), text: "xyz"))
    }
}
