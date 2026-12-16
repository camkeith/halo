import AppKit
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The notch shelf's cache (improve-notch-island D14, D15, D25, task 10.5): the outcome mapping fails closed, a
/// history change refreshes it, opening the hub reads nothing, stored password-field words never show, and a
/// deleted last dictation leaves the dial at once.
@MainActor @Suite struct RecentDictationsCacheTests {
    /// A store that counts its reads.
    final class CountingStore: RecentDictationsStore {
        let summaries: Mutex<[DictationSummary]>
        let reads = Mutex(0)
        private let afterListRead: @Sendable (Int) async -> Void
        private let beforeLookup: @Sendable () async throws -> Void

        init(
            _ summaries: [DictationSummary], afterListRead: @escaping @Sendable (Int) async -> Void = { _ in },
            beforeLookup: @escaping @Sendable () async throws -> Void = {}
        ) {
            self.summaries = Mutex(summaries)
            self.afterListRead = afterListRead
            self.beforeLookup = beforeLookup
        }

        func dictationSummaries(before: DictationSummary?, limit: Int) async throws -> [DictationSummary] {
            let count = reads.withLock {
                $0 += 1
                return $0
            }
            let snapshot = summaries.withLock { Array($0.prefix(limit)) }
            await afterListRead(count)
            return snapshot
        }

        func dictationSummary(id: String) async throws -> DictationSummary? {
            reads.withLock { $0 += 1 }
            try await beforeLookup()
            return summaries.withLock { list in list.first { $0.id == id } }
        }
    }

    private static func summary(_ id: String, _ outcome: DictationOutcomeCode?, minutesAgo: Double = 1)
        -> DictationSummary
    {
        DictationSummary(
            id: id, createdAt: Date().addingTimeInterval(-minutesAgo * 60), preview: "words of \(id)", appName: "Slack",
            audioMilliseconds: 12_000, state: .done, outcome: outcome, recovered: false, shownEqualsRaw: true)
    }

    // MARK: Mapping

    @Test(arguments: DictationOutcomeCode.allCases)
    func everyStoredCodeMapsAndOnlyDeliveredOnesShowWords(_ code: DictationOutcomeCode) {
        let row = RecentDictationsCache.row(Self.summary("a", code))
        let expected: DictationItemOutcome =
            switch code {
            case .inserted: .inserted
            case .insertedUnverified: .insertedUnverified
            case .copied: .copied
            case .held: .held
            case .cancelled: .cancelled
            case .failed: .failed
            case .recovered: .recovered
            }
        #expect(row.outcome == expected)
        let shows = [.inserted, .insertedUnverified, .copied, .cancelled].contains(code)
        let item = NotchShelf.items(
            rows: [row], lastDictationID: nil, limit: 3, showWords: true, hovered: "a", focused: nil)[0]
        #expect(item.showsCopy == shows)
        #expect((item.style == .words) == shows)
        #expect(item.text.contains("words of a") == shows)
    }

    @Test func aMissingOrUnknownCodeMapsToNilAndShowsNoWords() {
        #expect(RecentDictationsCache.outcome(nil) == nil)
        #expect(RecentDictationsCache.outcome(raw: nil) == nil)
        #expect(RecentDictationsCache.outcome(raw: "heldSecure") == nil)
        #expect(RecentDictationsCache.outcome(raw: "copied") == .copied)
        let row = RecentDictationsCache.row(Self.summary("a", nil))
        let item = NotchShelf.items(
            rows: [row], lastDictationID: nil, limit: 3, showWords: true, hovered: "a", focused: nil)[0]
        #expect(item.text == "Not inserted \u{00B7} \(row.time)")
        #expect(!item.showsCopy)
        #expect(item.accessibilityActions.isEmpty)
    }

    // MARK: Refresh and reads

    @Test func historyConsumerEvictsDeletedWordsBeforeBlockedReadsFinish() async {
        let session = UUID()
        let last = DictationHistory.key(session)
        let shelfStarted = RetryGate()
        let releaseShelf = RetryGate()
        let releaseLibrary = RetryGate()
        var libraryReloads = 0
        let store = CountingStore(
            [Self.summary(last, .inserted), Self.summary("recent", .copied), Self.summary("keep", .inserted)],
            afterListRead: { count in
                guard count == 2 else { return }
                await shelfStarted.open()
                await releaseShelf.wait()
            })
        let tools = NotchToolsRig()
        tools.last = LastTranscript(
            text: "Sample last dictation.", rawText: "sample last dictation", language: .en, time: Date(),
            cancelled: false, sessionID: session)
        tools.sync()
        let cache = RecentDictationsCache(lastSession: { session })
        var published: [[String]] = []
        cache.onRows = {
            published.append($0.map(\.id))
            tools.rig.host.setShelf($0)
        }
        cache.onLastDeleted = { tools.rig.host.lastDictationDeleted($0) }
        let (changes, events) = AsyncStream.makeStream(of: DictationHistoryChange.self)
        let consumer = Task {
            await AppDelegate.consumeHistoryChanges(
                changes, store: store, recent: cache,
                reloadLibrary: {
                    libraryReloads += 1
                    await releaseLibrary.wait()
                }, showRecovered: { _, _ in })
        }
        #expect(await eventually { cache.rows.map(\.id) == [last, "recent", "keep"] })
        #expect(tools.openDial()?.text == "Sample last dictation.")
        #expect(tools.dial?.slots[1]?.id == .paste)
        events.yield(.changed(id: "keep"))
        await shelfStarted.wait()
        #expect(await eventually { libraryReloads == 1 })

        store.summaries.withLock { $0.removeAll { $0.id == "recent" } }
        events.yield(.removed(id: "recent"))
        #expect(await eventually { cache.rows.map(\.id) == [last, "keep"] })
        #expect(tools.dial?.text == "Sample last dictation.")

        store.summaries.withLock { $0.removeAll { $0.id == last } }
        events.yield(.removed(id: last))
        #expect(await eventually { cache.rows.map(\.id) == ["keep"] && tools.dial?.text == nil })
        #expect(tools.dial?.slots[1] == nil && tools.dial?.slots[2] == nil && tools.dial?.slots[3] == nil)

        events.finish()
        await releaseShelf.open()
        await releaseLibrary.open()
        await consumer.value
        #expect(libraryReloads == 2)
        #expect(store.reads.withLock { $0 } == 3)
        #expect(published == [[last, "recent", "keep"], [last, "keep"], ["keep"]])
        #expect(tools.rig.host.shelfRows.map(\.id) == ["keep"])
    }

    @Test(arguments: [false, true])
    func aLateShelfReadCannotReplaceNewerRowsOrRepopulateAfterDetach(detach: Bool) async {
        let started = RetryGate()
        let release = RetryGate()
        let store = CountingStore(
            [Self.summary("old", .inserted)],
            afterListRead: { count in
                guard count == 1 else { return }
                await started.open()
                await release.wait()
            })
        let cache = RecentDictationsCache(lastSession: { nil })
        var published: [[String]] = []
        cache.onRows = { published.append($0.map(\.id)) }

        let old = Task { await cache.attach(store) }
        await started.wait()
        store.summaries.withLock { $0 = [Self.summary("new", .copied)] }
        await cache.apply(.changed(id: "new"))
        #expect(cache.rows.map(\.id) == ["new"])
        if detach { await cache.attach(nil) }

        await release.open()
        await old.value
        #expect(cache.rows.map(\.id) == (detach ? [] : ["new"]))
        #expect(published == (detach ? [["new"], []] : [["new"]]))
    }

    @Test(arguments: [false, true])
    func aStoreChangeImmediatelyClearsTheMountedShelf(detach: Bool) async throws {
        let started = RetryGate()
        let release = RetryGate()
        let old = CountingStore([Self.summary("old", .inserted)])
        let replacement = CountingStore(
            [Self.summary("new", .copied)],
            afterListRead: { _ in
                await started.open()
                await release.wait()
            })
        let tools = NotchToolsRig()
        let cache = RecentDictationsCache(lastSession: { nil })
        cache.onRows = { tools.rig.host.setShelf($0) }
        await cache.attach(old)
        tools.rig.update { $0.settings.showRecentDictations = true }
        _ = try #require(tools.openDial())
        tools.rig.host.perform(.toggleRecent)
        let oldRow = try #require(tools.dial?.shelf.first)
        #expect(oldRow.text == "words of old")
        #expect(oldRow.accessibilityLabel.contains("words of old"))
        #expect(oldRow.accessibilityActions == ["Copy"])

        let revision = cache.beginAttachment(detach ? nil : replacement)
        #expect(cache.rows.isEmpty)
        #expect(tools.rig.host.shelfRows.isEmpty)
        let refresh = Task { await cache.refresh(revision: revision) }
        if !detach { await started.wait() }
        #expect(tools.dial?.shelf.isEmpty == true)
        await release.open()
        await refresh.value

        if detach {
            #expect(tools.dial?.shelf.isEmpty == true)
        } else {
            if tools.dial?.shelf.isEmpty == true { tools.rig.host.perform(.toggleRecent) }
            let rows = try #require(tools.dial?.shelf)
            #expect(rows.map(\.id) == ["new"])
            #expect(rows.first?.text == "words of new")
            #expect(rows.first?.accessibilityLabel.contains("words of new") == true)
        }
    }

    @Test func anOldLibrarysMissingLookupCannotDeleteTheReplacementLibrarysLastDictation() async {
        let session = UUID()
        let started = RetryGate()
        let release = RetryGate()
        let oldStore = CountingStore(
            [],
            beforeLookup: {
                await started.open()
                await release.wait()
            })
        let replacement = CountingStore([Self.summary(DictationHistory.key(session), .inserted)])
        let cache = RecentDictationsCache(lastSession: { session })
        var deleted: [UUID] = []
        cache.onLastDeleted = { deleted.append($0) }
        await cache.attach(oldStore)

        let reload = Task { await cache.apply(.reloaded) }
        await started.wait()
        await cache.attach(replacement)
        await release.open()
        await reload.value

        #expect(deleted.isEmpty)
        #expect(cache.rows.map(\.id) == [DictationHistory.key(session)])
    }

    @Test func aLookupErrorDoesNotDeleteTheLastDictationOrPreventTheShelfRefresh() async {
        struct LookupFailure: Error {}
        let session = UUID()
        let store = CountingStore([], beforeLookup: { throw LookupFailure() })
        let cache = RecentDictationsCache(lastSession: { session })
        var deleted: [UUID] = []
        cache.onLastDeleted = { deleted.append($0) }
        await cache.attach(store)
        store.summaries.withLock { $0 = [Self.summary("recent", .inserted)] }

        await cache.apply(.reloaded)

        #expect(deleted.isEmpty)
        #expect(cache.rows.map(\.id) == ["recent"])
    }

    @Test func aHistoryChangeRefreshesAndOpeningTheHubReadsNothing() async throws {
        let store = CountingStore([Self.summary("b", .inserted), Self.summary("a", .inserted, minutesAgo: 2)])
        let tools = NotchToolsRig()
        let cache = RecentDictationsCache(lastSession: { nil })
        cache.onRows = { tools.rig.host.setShelf($0) }
        await cache.attach(store)
        #expect(cache.rows.map(\.id) == ["b", "a"])
        store.summaries.withLock { $0.insert(Self.summary("c", .copied, minutesAgo: 0), at: 0) }
        await cache.apply(.changed(id: "c"))
        #expect(cache.rows.map(\.id) == ["c", "b", "a"])
        #expect(tools.rig.host.shelfRows.map(\.id) == ["c", "b", "a"])

        tools.rig.update { $0.settings.showRecentDictations = true }
        let before = store.reads.withLock { $0 }
        let dial = try #require(tools.openDial())
        #expect(dial.slots[4]?.id == .recent)
        tools.rig.host.perform(.toggleRecent)
        let hub = try #require(tools.dial)
        #expect(hub.shelf.map(\.id) == ["c", "b", "a"])
        #expect(store.reads.withLock { $0 } == before)
    }

    // MARK: A real library

    private func dictate(_ store: LocalStore, _ text: String, outcome: DictationOutcomeCode) async throws -> UUID {
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: Date(), language: "en", mode: "pushToTalk", appName: "Safari", bundleID: nil,
            expiresAt: nil, audioExpiresAt: nil)
        try await store.appendJournal(id: id, samples: historySamples(16_000))
        try await store.finishDictationJournal(
            id: id,
            text: DictationTextFields(
                rawText: text, cleanedText: text, engine: SpeechEngineID.ultra.rawValue, language: "en",
                audioMilliseconds: 1_000, decodeMilliseconds: 210))
        try await store.setDictationOutcome(id: id, outcome)
        return id
    }

    @Test func aHeldRowShowsNoWordsAfterAnotherDictationAndAfterReopening() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let held = DictationHistory.key(try await dictate(fixture.store, "hunter2 secret", outcome: .held))
        let last = try await dictate(fixture.store, "see you at noon", outcome: .inserted)
        for store in [fixture.store, try await fixture.reopened()] {
            let cache = RecentDictationsCache(lastSession: { last })
            await cache.attach(store)
            let items = NotchShelf.items(
                rows: cache.rows, lastDictationID: DictationHistory.key(last), limit: 3, showWords: true,
                hovered: held, focused: nil)
            let item = try #require(items.first { $0.id == held })
            #expect(items.count == 1)
            #expect(!item.text.contains("hunter2"))
            #expect(!item.accessibilityLabel.contains("hunter2"))
            #expect(!item.showsCopy)
            #expect(item.accessibilityActions.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func recentCopyConfirmsOnlyAnAcceptedWrite(reject: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let words = "Synthetic explicit Recent copy"
        let id = DictationHistory.key(try await dictate(fixture.store, words, outcome: .inserted))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writer = ShelfCopyWriter(board, rejectsWrites: reject)
        var announcements: [String] = []
        var shelfHost: IslandHost?
        let model = DictationsModel(
            retry: DictationRetry(speech: ScriptedSpeech([]).transcriber, status: { DictationsModelTests.status }),
            player: TranscriptPlayer(
                output: TranscriptPlayerTests.FakeOutput(), clock: TestClock(), defaults: temporaryDefaults()),
            history: nil,
            pasteboard: writer, settings: temporaryHistorySettings(),
            environment: .init(
                announce: { announcements.append($0) },
                onCopiedIDs: { shelfHost?.setShelfCopied($0) }))
        await model.attach(fixture.store)
        var copies: [Task<Void, Never>] = []
        let rig = NotchRig(
            copyRow: { id, isEligible in
                copies.append(Task { await model.copyFromShelf(id: id, isEligible: isEligible) })
            })
        let tools = NotchToolsRig(rig: rig)
        shelfHost = rig.host
        let cache = RecentDictationsCache(lastSession: { nil })
        cache.onRows = { rig.host.setShelf($0) }
        await cache.attach(fixture.store)
        rig.update { $0.settings.showRecentDictations = true }
        _ = try #require(tools.openDial())
        rig.host.perform(.toggleRecent)
        try #require(tools.dial?.shelf.first?.accessibilityActions == ["Copy"])
        let copy = try #require(rig.canvas.actions).copyRow
        copy(id)
        let attempt = try #require(copies.last)
        await attempt.value

        #expect(writer.attempts == 1)
        #expect(board.string(forType: .string) == (reject ? nil : words))
        #expect(model.copiedID == (reject ? nil : id))
        #expect(announcements == (reject ? [] : ["Copied"]))
        let row = try #require(tools.dial?.shelf.first { $0.id == id })
        #expect(row.copyConfirmed == !reject)
        #expect(row.showsCopy == !reject)
        #expect(row.accessibilityActions == ["Copy"])
    }

    private final class ShelfCopyWriter: PasteboardWriting {
        let writer: PasteboardWriter
        let rejectsWrites: Bool
        private(set) var attempts = 0

        init(_ board: NSPasteboard, rejectsWrites: Bool) {
            writer = PasteboardWriter(pasteboard: board, sourceBundleID: "")
            self.rejectsWrites = rejectsWrites
        }

        var changeCount: Int { writer.changeCount }
        var accessBehavior: PasteboardAccess { writer.accessBehavior }
        var promiseServed: Bool { writer.promiseServed }
        func writePromise(_ text: String) -> PasteboardWriteResult { writer.writePromise(text) }
        func restore(_ snapshot: ClipboardSnapshot) -> Bool { writer.restore(snapshot) }
        func writePlain(_ text: String, markers: Bool, dictated: Bool) -> PasteboardWriteResult {
            attempts += 1
            if rejectsWrites { return .rejected(previous: changeCount, prepared: nil) }
            return writer.writePlain(text, markers: markers, dictated: dictated)
        }
    }

    @Test func retainedShelfCopyRequiresAnActionableRowAndDeliveredStoredWords() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = try await dictate(fixture.store, "sample held words", outcome: .inserted)
        let id = DictationHistory.key(session)
        let neighborSession = try await dictate(fixture.store, "sample delivered words", outcome: .copied)
        let neighbor = DictationHistory.key(neighborSession)
        let holdRead = Mutex(false)
        let readStarted = Mutex(false)
        let releaseRead = RetryGate()
        let store = GatedReads(fixture.store) { id in
            guard id == neighbor, holdRead.withLock({ $0 }) else { return }
            readStarted.withLock { $0 = true }
            await releaseRead.wait()
        }
        let models = DictationsModelTests()
        defer { models.pasteboard.releaseGlobally() }
        let model = await models.makeModel(store, speech: ScriptedSpeech([]).transcriber)
        var copies: [Task<Void, Never>] = []
        let rig = NotchRig(
            clock: { 10 },
            copyRow: { id, isEligible in
                copies.append(Task { await model.copyFromShelf(id: id, isEligible: isEligible) })
            })
        let tools = NotchToolsRig(rig: rig)
        let cache = RecentDictationsCache(lastSession: { nil })
        cache.onRows = { rig.host.setShelf($0) }
        await cache.attach(fixture.store)
        rig.update { $0.settings.showRecentDictations = true }
        _ = try #require(tools.openDial())
        rig.host.perform(.toggleRecent)
        let copy = try #require(rig.canvas.actions).copyRow
        let hub = try #require(tools.dial)
        #expect(hub.shelf.first { $0.id == id }?.accessibilityActions == ["Copy"])
        let untouched = models.pasteboard.changeCount

        // Before the history refresh arrives, the newly held record still looks actionable in the hub.
        try await fixture.store.setDictationOutcome(id: session, .held)
        copy(id)
        await copies.last?.value
        #expect(copies.count == 1)
        #expect(models.pasteboard.changeCount == untouched)
        #expect(models.spoken.lines.isEmpty)

        await cache.apply(.changed(id: id))
        #expect(tools.dial?.shelf.first { $0.id == id }?.accessibilityActions.isEmpty == true)
        copy(id)
        await copies.last?.value
        #expect(copies.count == 1)
        #expect(models.pasteboard.changeCount == untouched)

        copy(neighbor)
        await copies.last?.value
        #expect(copies.count == 2)
        #expect(models.pasteboard.string(forType: .string) == "sample delivered words")
        #expect(models.spoken.lines == ["Copied"])
        let afterCopy = models.pasteboard.changeCount

        // Closing the hub while a valid Copy reads the store also revokes that in-flight action.
        holdRead.withLock { $0 = true }
        copy(neighbor)
        let inFlight = try #require(copies.last)
        #expect(await eventually { readStarted.withLock { $0 } })
        rig.host.perform(.toggleRecent)
        #expect(tools.dial?.shelf.isEmpty == true)
        copy(neighbor)
        await releaseRead.open()
        await inFlight.value
        #expect(copies.count == 3)
        #expect(models.pasteboard.changeCount == afterCopy)
        #expect(models.spoken.lines == ["Copied"])
    }

    enum DeletionCleanup: CaseIterable { case succeeds, failsWithPaste, failsWithRetry }

    @Test(arguments: [false, true], DeletionCleanup.allCases)
    func committedDeletionRevokesRetainedNoticeAndDialActions(bulk: Bool, cleanup: DeletionCleanup) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = try await dictate(fixture.store, "sample deleted words", outcome: .copied)
        let id = DictationHistory.key(session)
        let other = DictationHistory.key(try await dictate(fixture.store, "other sample words", outcome: .copied))
        let active = UUID()
        try await fixture.store.beginDictationJournal(
            id: active, createdAt: Date(), language: "en", mode: "pushToTalk", appName: nil, bundleID: nil,
            expiresAt: nil, audioExpiresAt: nil)
        let audioDirectory = fixture.root.appending(path: "Audio").path
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: audioDirectory) }
        if cleanup != .succeeds {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: audioDirectory)
        }
        var revoked: Set<String> = []
        var audioAtCommit: [String] = []
        var announcements: [String] = []
        let resultCenter = NoticeCenter(
            .init(announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        let shelfStarted = RetryGate()
        let releaseShelf = RetryGate()
        let shelf = CountingStore(
            [Self.summary(id, .copied)],
            afterListRead: { count in
                guard count == 2 else { return }
                await shelfStarted.open()
                await releaseShelf.wait()
            })
        var pasted: [UUID] = []
        var retried: [UUID] = []
        var wordActions: [DialAction] = []
        var effects = NoticeCenter.Effects()
        effects.pasteLast = { pasted.append($0) }
        effects.canFinishRetry = { _ in true }
        effects.retry = {
            retried.append($0)
            return nil
        }
        let rig = NotchRig(
            effects: effects, clock: { 10 },
            perform: {
                wordActions.append($0)
                return true
            })
        let status = StatusItemController(
            openWindow: {}, openOnboarding: {}, openDiagnostics: {}, menuWillShow: {})
        rig.notices.status = status
        let tools = NotchToolsRig(rig: rig)
        tools.last = LastTranscript(
            text: "Sample deleted words.", rawText: "sample deleted words", language: .en, time: Date(),
            cancelled: false, sessionID: session)
        tools.sync()
        let cache = RecentDictationsCache(lastSession: { tools.last?.sessionID })
        cache.onRows = { rig.host.setShelf($0) }
        cache.onLastDeleted = { rig.host.lastDictationDeleted($0) }
        let settings = temporaryHistorySettings()
        let history = DictationHistory(settings: settings, pausePlayback: {})
        let model = DictationsModel(
            retry: DictationRetry(speech: ScriptedSpeech([]).transcriber, status: { DictationsModelTests.status }),
            player: TranscriptPlayer(
                output: TranscriptPlayerTests.FakeOutput(), clock: TestClock(), defaults: temporaryDefaults()),
            history: history,
            pasteboard: PasteboardWriter(pasteboard: NSPasteboard.withUniqueName(), sourceBundleID: ""),
            settings: settings,
            environment: .init(
                dictationsDeleted: { ids in
                    revoked.formUnion(ids)
                    audioAtCommit = fixture.audioFiles().filter { $0.hasPrefix("Audio/") }
                    AppDelegate.revokeDeletedDictations(ids, recent: cache, notices: rig.notices)
                },
                postLibraryOutcome: { resultCenter.post(NoticeCatalog.library($0)) },
                announce: { announcements.append($0) }))
        await model.attach(fixture.store)
        let changes = await history.changes()
        let consumer = Task {
            await AppDelegate.consumeHistoryChanges(
                changes, store: shelf, recent: cache, reloadLibrary: {}, showRecovered: { _, _ in })
        }
        defer { consumer.cancel() }
        #expect(await eventually { cache.rows.map(\.id) == [id] })
        let dial = try #require(tools.openDial())
        let paste = try #require(dial.slots[1]?.action)
        let copy = try #require(dial.slots[2]?.action)
        let canvasActions = try #require(rig.canvas.actions)
        let outcome: DictationOutcome = .failed(.copiedInstead(.couldNotType, appName: "Notes"))
        let retry = cleanup == .failsWithRetry
        rig.notices.dictationEnded(
            retry ? .failed(.transcriptionFailed) : outcome, sessionID: session,
            context: .init(saved: true, audioKept: retry))
        let notice = try #require(rig.notices.queue.visible?.notice)
        let notchAction = try #require(rig.canvas.commits.last?.content.noticeSlots[6]?.action)
        rig.notices.hotkeyDown()
        rig.update { _ in }
        #expect(notice.action?.effect == (retry ? .retryTranscription : .pasteLast))
        if !retry {
            #expect(rig.notices.queue.menuLine(at: 10) == notice)
            #expect(rig.notices.queue.statusFigure(at: 10) == notice)
        }
        let menuAction = status.preparedMenu().item(withTitle: "Paste into Notes")
        let retainedMenuAction = try menuAction.map { try #require($0.copy() as? NSMenuItem) }
        let target = menuAction?.target
        if !retry { _ = try #require(retainedMenuAction) }
        await history.post(.changed(id: id))
        await shelfStarted.wait()
        shelf.summaries.withLock { $0 = [] }

        let expectedResult: DictationDeletion = cleanup == .succeeds ? .finished : .cleanupIncomplete
        if bulk {
            let warning = cleanup == .succeeds ? nil : DictationsCopy.deleteCleanupIncomplete
            let privacy = HistorySettingsModel(settings: settings, deleteAll: { await model.deleteAll() })
            privacy.store = fixture.store
            await privacy.deleteAll()
            #expect(privacy.state.deletion == expectedResult)
            #expect(privacy.state.deletionWarning == warning)
        } else {
            #expect(await model.delete(id: id) == expectedResult)
            #expect(
                announcements
                    == (cleanup == .succeeds
                        ? [] : ["Erasure incomplete Dictation removed. Some data could not be erased."]))
        }
        #expect(try await fixture.store.dictation(id: id) == nil)
        #expect((try await fixture.store.dictation(id: other) == nil) == bulk)
        #expect(revoked == (bulk ? [id, other] : [id]))
        #expect(audioAtCommit.count == 2)
        if !bulk { try await fixture.store.deleteDictation(id: DictationHistory.key(active)) }
        try await fixture.store.appendJournal(id: active, samples: historySamples(16_000))
        #expect(try await fixture.store.dictation(id: DictationHistory.key(active))?.state == .recording)
        let remainingAudio = cleanup == .succeeds ? (bulk ? 0 : 1) : 2
        #expect(fixture.audioFiles().filter { $0.hasPrefix("Audio/") }.count == remainingAudio)
        #expect(cache.rows.isEmpty)
        #expect(rig.notices.queue.menuLine(at: 10) == nil)
        #expect(rig.notices.queue.statusFigure(at: 10) == nil)
        if let retainedMenuAction {
            #expect(menuAction?.isHidden == true)
            let selector = try #require(retainedMenuAction.action)
            #expect(NSApp.sendAction(selector, to: target, from: retainedMenuAction))
        }
        canvasActions.perform(notchAction)
        canvasActions.performTranscript(paste, session)
        canvasActions.performTranscript(copy, session)
        #expect(pasted.isEmpty)
        #expect(wordActions.isEmpty)
        await rig.notices.retry(session: session)
        #expect(retried.isEmpty)
        await releaseShelf.open()
        consumer.cancel()
        await consumer.value
        #expect(cache.rows.isEmpty)

        let replacement = UUID()
        rig.notices.apply(.init())
        rig.notices.dictationEnded(outcome, sessionID: replacement, context: .init())
        let current = try #require(rig.notices.queue.visible?.notice)
        rig.notices.hotkeyDown()
        rig.update { _ in }
        let figure = try #require((tools.dial ?? tools.openDial())?.statusFigure)
        #expect(figure == .notice(current))
        canvasActions.perform(StatusFigure.notice(notice).action)
        #expect(rig.notices.queue.visible == nil)
        #expect(rig.notices.queue.statusFigure(at: 10) == current)
        canvasActions.perform(figure.action)
        #expect(rig.notices.queue.visible?.notice == current)
        rig.notices.act(on: current)
        #expect(pasted == [replacement])
        tools.last?.sessionID = replacement
        tools.sync()
        canvasActions.performTranscript(copy, session)
        canvasActions.performTranscript(copy, replacement)
        #expect(wordActions == [copy])
    }

    @Test func deletingTheLastDictationEmptiesTheDialsWordsAndSlots() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = try await dictate(fixture.store, "see you at noon", outcome: .inserted)
        let tools = NotchToolsRig()
        tools.last = LastTranscript(
            text: "See you at noon.", rawText: "see you at noon", language: .en, time: Date(), cancelled: false,
            sessionID: session)
        tools.sync()
        let cache = RecentDictationsCache(lastSession: { session })
        cache.onRows = { tools.rig.host.setShelf($0) }
        cache.onLastDeleted = { tools.rig.host.lastDictationDeleted($0) }
        await cache.attach(fixture.store)
        let before = try #require(tools.openDial())
        #expect(before.text == "See you at noon.")
        #expect(before.slots[1]?.id == .paste)

        try await fixture.store.deleteDictation(id: DictationHistory.key(session))
        await cache.apply(.removed(id: DictationHistory.key(session)))
        let after = try #require(tools.dial)
        #expect(after.text == nil)
        #expect(after.slots[1] == nil && after.slots[2] == nil && after.slots[3] == nil)
        #expect(cache.rows.isEmpty)
    }

    @Test func aReloadThatLostTheLastDictationAlsoClearsIt() async throws {
        let store = CountingStore([Self.summary("other", .inserted)])
        let session = UUID()
        var deleted: [UUID] = []
        let cache = RecentDictationsCache(lastSession: { session })
        cache.onLastDeleted = { deleted.append($0) }
        await cache.attach(store)
        await cache.apply(.reloaded)
        #expect(deleted == [session])
    }
}

extension RecentDictationsCache {
    fileprivate func attach(_ store: (any RecentDictationsStore)?) async {
        await refresh(revision: beginAttachment(store))
    }

    fileprivate func apply(_ change: DictationHistoryChange) async {
        if let revision = record(change) { await refresh(revision: revision) }
    }
}
