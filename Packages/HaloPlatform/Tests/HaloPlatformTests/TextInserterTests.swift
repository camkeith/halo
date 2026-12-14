import AppKit
import Carbon.HIToolbox
import CoreGraphics
import HaloPlatform
import Synchronization
import Testing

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
            .value(within: .seconds(5), clock: SystemInsertionClock())
        #expect(small == nil)
        let whole = try #require(
            await ClipboardSnapshotter(name: name).start().value(within: .seconds(5), clock: SystemInsertionClock()))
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
