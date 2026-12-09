import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The live main window model (add-library-views D1, D3, D9, D12, D14, D20): search ordering, menu commands and
/// their validation, Copy, Undo and Redo through the window's undo manager, and the unavailable state. Stores are
/// temporary with `MemoryKeyStore`; defaults use a suite; Copy uses a private pasteboard.
@Suite @MainActor struct LibraryWindowModelTests {
    // MARK: Search (D9)

    @Test func outOfOrderCompletionKeepsNewerResults() async throws {
        let stub = SearchStub(holdFirst: true)
        let model = LibraryWindowModel(store: nil, search: stub.search, defaults: LibraryTestStore.defaults())
        model.state.lens.query = "alpha"
        try await waitUntil { await stub.calls == 1 }
        model.state.lens.query = "beta"
        try await waitUntil { model.state.search?.query == "beta" }
        await stub.releaseFirst()
        try await waitUntil { await stub.finished == 2 }
        // Give the stale answer every chance to land.
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.state.search?.query == "beta")
        #expect(model.state.search?.groups.first?.rows.first?.title == "beta hit")
    }

    @Test func searchHandOffFromPaletteKeepsTextAndShowsResults() async throws {
        let stub = SearchStub(holdFirst: false)
        let model = LibraryWindowModel(store: nil, search: stub.search, defaults: LibraryTestStore.defaults())
        model.perform(.palette)
        var overlay = CommandOverlayState(
            mode: .palette, context: model.state.paletteContext,
            catalog: OverlayCatalog(snapshot: model.state.snapshot, registry: model.state.registry))
        overlay.setText("pricing")
        let last = try #require(overlay.rows.last)
        #expect(last.title == "Search for 'pricing'")
        _ = model.state.run(last.target)
        #expect(model.state.overlay == nil)
        #expect(model.state.lens.query == "pricing")
        try await waitUntil { model.state.search?.query == "pricing" }
        #expect(model.state.search?.groups.first?.rows.first?.title == "pricing hit")
    }

    // MARK: Menu commands (D14)

    @Test func windowClosedOpensWithHomeSelected() async throws {
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        delegate.libraryModel.perform(.section(.dictations))
        delegate.mainWindowController?.window.close()
        #expect(delegate.mainWindowController?.window.isVisible != true)

        let item = NSMenuItem(title: "Home", action: #selector(AppDelegate.showLibrarySection(_:)), keyEquivalent: "1")
        item.representedObject = LibrarySection.home.rawValue
        delegate.showLibrarySection(item)

        let window = try #require(delegate.mainWindowController?.window)
        #expect(window.isVisible)
        #expect(delegate.libraryModel.state.destination == .section(.home))
    }

    @Test func modeNotInSectionIsDisabled() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        model.perform(.section(.dictations))
        #expect(!controller.validateMenuItem(modeItem(.calendar)))
        #expect(controller.validateMenuItem(modeItem(.list)))
        model.perform(.section(.home))
        #expect(controller.validateMenuItem(modeItem(.calendar)))
    }

    /// With Dictations owned, the View menu offers its modes, Timeline (the owner's list) and List (DESIGN.md), and
    /// not Calendar (D3, D18).
    @Test func ownedDictationsOffersItsModes() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        model.state.ownedSections = LibraryOwnerViews.sections
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        model.perform(.section(.dictations))
        #expect(controller.validateMenuItem(modeItem(.timeline)))
        #expect(controller.validateMenuItem(modeItem(.list)))
        #expect(!controller.validateMenuItem(modeItem(.calendar)))
    }

    /// The toolbar's count is the number of rows each Dictations sample shows, never the library's when they differ
    /// (history off with one recovered dictation).
    @Test func subtitleCountsTheRowsShown() {
        let samples: [DictationsFixtures.Sample] = [
            .empty, .historyOff, .historyOffRecovered, .locked, .loading, .list, .detail, .detailCleaned, .playing,
            .recovered, .untranscribed, .audioExpired, .audioUnreadable, .retrying, .retryFailed,
        ]
        for sample in samples {
            let rows = DictationsFixtures.state(sample).rowCount
            let expected = rows == 0 ? "" : ItemKind.dictation.count(rows)
            #expect(DictationsFixtures.windowState(sample).subtitle == expected, "\(sample)")
        }
        #expect(DictationsFixtures.windowState(.historyOffRecovered).subtitle == "1 dictation")
    }

    /// The Dictations list reports its rows and fineness: Home draws the fineness, and the toolbar counts the rows
    /// the list shows.
    @Test func dictationRowsReachTheLibrary() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        model.state = LibraryFixtures.state(registry: LibraryFixtures.shipping)
        let id = model.state.snapshot.dictations[0].id
        let fineness = DictationFineness(
            perMille: 900, line: "90% your words, 10% cleaned up", compactLine: "90% your words",
            popover: "fineness 900")
        model.setDictationRows(fineness: [id: fineness], showFineness: true, rowDates: [LibraryFixtures.now])
        #expect(model.state.snapshot.dictations[0].fineness == fineness)
        #expect(model.state.snapshot.dictations.dropFirst().allSatisfy { $0.fineness == nil })
        model.state.select(.section(.dictations))
        #expect(model.state.subtitle == "1 dictation")
        model.setDictationRows(fineness: [:], showFineness: false, rowDates: nil)
        #expect(!model.state.showFineness)
        #expect(model.state.snapshot.dictations[0].fineness == nil)
        #expect(model.state.ownerRowDates.isEmpty)
    }

    /// Opening a dictation from Home goes to Dictations, which clears the recovered flag (add-dictation-history
    /// D4), and pushes its detail there.
    @Test func openingADictationFromHomeShowsDictations() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        model.state.ownedSections = LibraryOwnerViews.sections
        let shown = ShownCount()
        model.host.dictationsShown = { shown.value += 1 }
        model.state.open(.item(.dictation, "d1"))
        #expect(model.state.destination == .section(.dictations))
        #expect(model.state.path == [.item(.dictation, "d1")])
        #expect(shown.value == 1)
    }

    @Test func backIsDisabledAtRootAndKeepsPlace() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        model.state = LibraryFixtures.state(registry: LibraryFixtures.shipping)
        // The library's own item push (D3), with no owner for Dictations; the owned route is tested above.
        model.state.ownedSections = []
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        let back = NSMenuItem(title: "Back", action: #selector(AppDelegate.libraryBack(_:)), keyEquivalent: "[")
        #expect(!controller.validateMenuItem(back))

        let selection: Set<String> = ["dictation:dictation-3"]
        model.state.selection = selection
        model.state.open(.item(.dictation, "dictation-3"))
        #expect(controller.validateMenuItem(back))
        controller.libraryBack(nil)
        #expect(model.state.path.isEmpty)
        #expect(model.state.selection == selection)
        #expect(model.state.destination == .section(.home))
        #expect(!controller.validateMenuItem(back))
    }

    // MARK: Footer (D2)

    @Test func footerNamesModelAndOpensModels() {
        let ready: [ModelSpec.ID: ModelReadiness] = [ModelRegistry.parakeetUltra.id: .ready(URL(filePath: "/"))]
        let name = LibraryWindowModel.speechModelName(readiness: ready)
        #expect(name == "Parakeet Ultra")
        #expect(LibraryWindowModel.speechModelName(readiness: [:]) == nil)

        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        var tabs: [String?] = []
        model.host = LibraryWindowModel.Host(openSettings: { tabs.append($0) })
        let actions = model.makeActions()

        model.setInputs(modelName: name, dictationKeyName: "Fn", hasLastTranscript: false, copyLastTranscriptHint: nil)
        #expect(model.state.footer.title == "Parakeet Ultra")
        #expect(model.state.footer.subtitle == "On this Mac")
        actions.openModelSettings()

        model.setInputs(modelName: nil, dictationKeyName: "Fn", hasLastTranscript: false, copyLastTranscriptHint: nil)
        #expect(model.state.footer.title == "Get a speech model")
        #expect(model.state.footer.subtitle == nil)
        actions.openModelSettings()

        #expect(tabs == ["Models", "Models"])
    }

    // MARK: Copy (D3)

    @Test func copyTwoRowsJoinsTextsInRowOrder() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let older = try await store.store.insertDictation(
            rawText: "send the deck uh to ana", cleanedText: "Send the deck to Ana.", bundleID: nil,
            createdAt: LibraryFixtures.now.addingTimeInterval(-3_600))
        let newer = try await store.store.insertDictation(
            rawText: "Book the venue walkthrough.", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.github.camkeith.halo.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let model = LibraryWindowModel(
            store: store.store, defaults: LibraryTestStore.defaults(), pasteboard: pasteboard,
            calendar: LibraryFixtures.calendar)
        var announced: [String] = []
        model.announce = { announced.append($0) }
        await model.storeOpened()
        #expect(model.state.load == .ready)

        model.state.selection = [
            LibraryWindowState.rowID(.dictation, older), LibraryWindowState.rowID(.dictation, newer),
        ]
        // The Timeline draws in chronological order (improve-timeline D2), so the older row comes first.
        #expect(model.state.selectedDictationIDs == [older, newer])
        await model.copyDictations(model.state.selectedDictationIDs)
        #expect(pasteboard.string(forType: .string) == "Send the deck to Ana.\n\nBook the venue walkthrough.")
        #expect(announced == ["Copied 2 dictations"])
        #expect(
            model.state.copied == [
                LibraryWindowState.rowID(.dictation, newer), LibraryWindowState.rowID(.dictation, older),
            ])
    }

    // MARK: Undo and Redo (D12)

    @Test func undoMoveToTrash() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Q1 planning", body: "Goals", createdAt: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)

        model.moveToTrash([note])
        try await waitUntil { undo.canUndo }
        #expect(undo.undoActionName == "Move to Trash")
        #expect(try await store.store.trashRows().map(\.id) == [note])

        undo.undo()
        try await waitUntil { try await store.store.trashRows().isEmpty }
        try await waitUntil { model.state.snapshot.notes.map(\.id) == [note] }
    }

    @Test func undoRestore() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Old roadmap", body: "Ideas", createdAt: LibraryFixtures.now)
        try await store.store.trashNote(id: note, at: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)
        #expect(model.state.trash.map(\.id) == [note])

        model.restore([note])
        try await waitUntil { undo.canUndo }
        #expect(undo.undoActionName == "Restore")
        #expect(try await store.store.trashRows().isEmpty)

        undo.undo()
        try await waitUntil { try await store.store.trashRows().map(\.id) == [note] }
        try await waitUntil { model.state.trash.map(\.id) == [note] }
    }

    @Test func undoRedoUndoMoveToFolder() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Q1 planning", body: "Goals", createdAt: LibraryFixtures.now)
        try await store.store.createFolder(name: "Work", parentID: nil, at: LibraryFixtures.now)
        let folderID = try #require(try await store.store.folders().first?.id)
        let (model, undo) = await notesModel(store)
        func folderOfNote() async throws -> String? {
            try await store.store.libraryRows(.note).first { $0.id == note }?.folderID
        }

        model.makeActions().fileNotes([note], folderID)
        try await waitUntil { undo.canUndo }
        #expect(undo.undoActionName == "Move to Folder")
        #expect(try await folderOfNote() == folderID)

        undo.undo()
        try await waitUntil { try await folderOfNote() == nil }
        try await waitUntil { undo.canRedo }
        #expect(undo.redoActionName == "Move to Folder")

        undo.redo()
        try await waitUntil { try await folderOfNote() == folderID }
        try await waitUntil { undo.canUndo }

        undo.undo()
        try await waitUntil { try await folderOfNote() == nil }
        try await waitUntil { model.state.snapshot.notes.first?.folderID == nil }
    }

    /// A filing that changes nothing registers no Undo, so Edit › Undo never holds a step that does nothing.
    @Test func aFilingThatChangesNothingRegistersNoUndo() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Q1 planning", body: "Goals", createdAt: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)

        model.makeActions().fileNotes([note], nil)
        model.makeActions().tagNotes([note], "review")
        try await waitUntil { undo.canUndo }
        #expect(undo.undoActionName == "Tag")
        undo.undo()
        try await waitUntil { try await store.store.tags().isEmpty }
        try await waitUntil { model.state.snapshot.notes.first?.tagIDs.isEmpty == true }
        #expect(!undo.canUndo)
    }

    /// Undo of a tagging after one of its notes was erased changes nothing, says why, and leaves no Redo.
    @Test func undoAfterAPurgeReportsItAndLeavesNoRedo() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let erased = try await store.store.insertNote(title: "Old", body: "a", createdAt: LibraryFixtures.now)
        let kept = try await store.store.insertNote(title: "Plan", body: "b", createdAt: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)

        model.makeActions().tagNotes([erased, kept], "review")
        try await waitUntil { undo.canUndo }
        try await store.store.trashNote(id: erased, at: LibraryFixtures.now)
        try await store.store.deleteNoteNow(id: erased)

        undo.undo()
        try await waitUntil { model.state.alert != nil }
        #expect(model.state.alert == .undoUnavailable("This change can't be undone because a note in it was erased."))
        #expect(model.state.alert?.isNotice == true)
        #expect(model.state.copy(for: .undoKeptLaterChange).confirm == "OK")
        #expect(!undo.canRedo)
        #expect(try await store.store.tags().first?.noteCount == 1)
    }

    /// A refusal the sheet could not predict (here a tag renamed in the store since the snapshot loaded) is shown in
    /// a notice, never swallowed, and registers no Undo.
    @Test func aRefusedWriteShowsANotice() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Plan", body: "a", createdAt: LibraryFixtures.now)
        try await store.store.tagNotes(ids: [note], path: "project/halo", at: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)
        try await store.store.tagNotes(ids: [note], path: "work/halo", at: LibraryFixtures.now)
        let project = try #require(try await store.store.tags().first { $0.path == "project/halo" }).id

        model.makeActions().renameTag(project, "work/halo")
        try await waitUntil { model.state.alert != nil }
        #expect(model.state.alert == .changeNotMade("Another tag already has one of the new names."))
        #expect(model.state.alert?.isNotice == true)
        #expect(!undo.canUndo)
    }

    // MARK: Load states (D20)

    @Test func storeErrorIsUnavailableAndTryAgainLoads() async throws {
        let keys = FailingOnceKeyStore()
        let store = try await LibraryTestStore(keys: keys, open: false)
        defer { store.remove() }
        let model = LibraryWindowModel(store: store.store, defaults: LibraryTestStore.defaults())
        #expect(model.state.load == .loading)

        // As AppDelegate.openStore reports a failed open.
        do {
            try await store.store.open()
            Issue.record("the first open should fail")
        } catch {
            model.storeOpenFailed()
        }
        #expect(model.state.load == .unavailable)
        guard case .unavailable(let copy) = model.state.body(elapsed: .infinity) else {
            Issue.record("expected the unavailable state, got \(model.state.body(elapsed: .infinity))")
            return
        }
        #expect(copy.title == "Couldn't open your library")
        #expect(copy.sentence == "Your dictations are still on this Mac.")

        // A query typed into the window still shows why, with Try Again, never a blank column.
        model.state.lens.query = "pricing"
        #expect(!model.state.showsSearchResults)
        guard case .unavailable = model.state.body(elapsed: .infinity) else {
            Issue.record("a query over an unread library hides the unavailable state")
            return
        }
        model.state.lens.query = ""

        await model.tryAgain()
        #expect(model.state.load == .ready)
        if case .empty = model.state.body(elapsed: .infinity) {
        } else {
            Issue.record("an opened, empty library shows the empty state")
        }
    }

    // MARK: Timeline rail (improve-timeline D13)

    @Test func onlyListeningIsLive() {
        let session = UUID()
        #expect(LibraryWindowModel.isLive(.listening(.pushToTalk, sessionID: session)))
        #expect(LibraryWindowModel.isLive(.listening(.handsFree, sessionID: session)))
        #expect(!LibraryWindowModel.isLive(.idle))
        #expect(!LibraryWindowModel.isLive(.paused(.handsFree, sessionID: session)))
        #expect(!LibraryWindowModel.isLive(.finalizing(sessionID: session)))
        #expect(!LibraryWindowModel.isLive(nil))
    }

    @Test func liveInputDoesNotRebuildTheRail() throws {
        let model = LibraryWindowModel(
            store: nil, defaults: LibraryTestStore.defaults(), calendar: LibraryFixtures.calendar,
            currentDate: { LibraryFixtures.now })
        model.state.snapshot = LibrarySnapshot(dictations: [Self.dictation("d1", minutesAgo: 60)])
        let revision = try #require(Self.railRevision(model.state))
        model.setInputs(
            modelName: nil, dictationKeyName: "Fn", hasLastTranscript: false, copyLastTranscriptHint: nil,
            isLive: true)
        #expect(model.state.isLive)
        #expect(Self.railRevision(model.state) == revision)
        model.setInputs(
            modelName: nil, dictationKeyName: "Fn", hasLastTranscript: false, copyLastTranscriptHint: nil,
            isLive: false)
        #expect(!model.state.isLive)
        #expect(Self.railRevision(model.state) == revision)
    }

    /// At midnight the clock moves, the model notifies, and the old rows' "Today" becomes "Yesterday".
    @Test func dayChangeMovesTheClock() async throws {
        let wall = WallClock(LibraryFixtures.now)
        let center = NotificationCenter()
        let model = LibraryWindowModel(
            store: nil, defaults: LibraryTestStore.defaults(), calendar: LibraryFixtures.calendar,
            currentDate: { wall.now }, notificationCenter: center)
        let item = Self.dictation("d1", minutesAgo: 60)
        model.state.snapshot = LibrarySnapshot(dictations: [item])
        #expect(model.state.fixedNow == nil)
        #expect(model.state.now == LibraryFixtures.now)
        #expect(Self.header(item, model.state) == "Today")
        let rail = model.state.timelineRail

        wall.now = LibraryFixtures.now.addingTimeInterval(86_400)
        let changed = ChangeFlag()
        withObservationTracking {
            _ = model.state
        } onChange: {
            changed.fired.store(true, ordering: .relaxed)
        }
        center.post(name: .NSCalendarDayChanged, object: nil)
        try await waitUntil { changed.fired.load(ordering: .relaxed) && model.state.clock == wall.now }
        #expect(Self.header(item, model.state) == "Yesterday")
        #expect(model.state.timelineRail != rail)
    }

    @Test func systemClockChangeMovesTheClock() async throws {
        let wall = WallClock(LibraryFixtures.now)
        let center = NotificationCenter()
        let model = LibraryWindowModel(
            store: nil, defaults: LibraryTestStore.defaults(), calendar: LibraryFixtures.calendar,
            currentDate: { wall.now }, notificationCenter: center)
        model.state.snapshot = LibrarySnapshot(dictations: [Self.dictation("d1", minutesAgo: 60)])
        let revision = try #require(Self.railRevision(model.state))

        wall.now = LibraryFixtures.now.addingTimeInterval(-1_800)
        let changed = ChangeFlag()
        withObservationTracking {
            _ = model.state
        } onChange: {
            changed.fired.store(true, ordering: .relaxed)
        }
        center.post(name: .NSSystemClockDidChange, object: nil)
        try await waitUntil { changed.fired.load(ordering: .relaxed) }
        #expect(model.state.clock == wall.now)
        #expect(model.state.now == wall.now)
        #expect(Self.railRevision(model.state) != revision)
    }

    @Test(arguments: [NSWorkspace.didWakeNotification, .NSSystemClockDidChange])
    func visibleClockRealignsAfterTimeResync(_ notice: Notification.Name) async throws {
        let start = Date(timeIntervalSinceReferenceDate: 600)
        let wall = WallClock(start.addingTimeInterval(10))
        let clock = TestClock()
        let center = NotificationCenter()
        let workspace = NotificationCenter()
        let model = LibraryWindowModel(
            store: nil, defaults: LibraryTestStore.defaults(), currentDate: { wall.now },
            notificationCenter: center, workspaceNotificationCenter: workspace,
            minuteClock: clock)
        model.setWindowVisible(true)
        defer { model.setWindowVisible(false) }
        try #require(await eventually { clock.sleepers == 1 })

        // The original sleep has 50 seconds left, but the resynced wall clock is five seconds from a boundary.
        wall.now = start.addingTimeInterval(175)
        let sender = notice == NSWorkspace.didWakeNotification ? workspace : center
        sender.post(name: notice, object: nil)
        #expect(model.state.now == wall.now)
        try #require(await eventually { clock.sleepers == 1 })

        wall.now = start.addingTimeInterval(179)
        clock.advance(by: .seconds(4))
        #expect(clock.sleepers == 1)
        #expect(model.state.now == start.addingTimeInterval(175))
        wall.now = start.addingTimeInterval(180)
        clock.advance(by: .seconds(1))
        #expect(await eventually { model.state.now == wall.now })

        model.setWindowVisible(false)
        #expect(await eventually { clock.sleepers == 0 })
    }

    /// A dictation new since the last load arrives with motion and leaves `arrivals` once its 370 ms are over,
    /// including a five-minute hands-free one; the first load and a recovered dictation never arrive.
    @Test func newDictationsArriveAndLeave() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let now = Date()
        _ = try await store.store.insertDictation(
            rawText: "Earlier words.", cleanedText: nil, bundleID: nil, createdAt: now.addingTimeInterval(-7_200))
        let model = LibraryWindowModel(
            store: store.store, defaults: LibraryTestStore.defaults(), calendar: LibraryFixtures.calendar)
        await model.storeOpened()
        #expect(model.state.snapshot.dictations.count == 1)
        #expect(model.state.arrivals.isEmpty)

        let fresh = try await store.store.insertDictation(
            rawText: "Book the venue walkthrough.", cleanedText: nil, bundleID: nil, createdAt: now)
        await model.reload()
        #expect(model.state.arrivals == [fresh])
        try await waitUntil(timeout: timingBudget(.milliseconds(500))) { model.state.arrivals.isEmpty }

        let long = try await store.store.insertDictation(
            rawText: "A long hands-free dictation.", cleanedText: nil, bundleID: nil,
            createdAt: Date().addingTimeInterval(-300))
        await model.reload()
        #expect(model.state.arrivals == [long])
        try await waitUntil(timeout: timingBudget(.milliseconds(500))) { model.state.arrivals.isEmpty }

        // A dictation cut off by a crash comes back at the next open as recovered: no motion.
        let id = UUID()
        try await store.store.beginDictationJournal(
            id: id, createdAt: Date().addingTimeInterval(-60), language: "en", mode: "handsFree", appName: nil,
            bundleID: nil, expiresAt: nil, audioExpiresAt: nil)
        try await store.store.appendJournal(id: id, samples: historySamples(24_000))
        await store.store.close()
        try await store.store.open()
        await model.reload()
        let recovered = DictationHistory.key(id)
        #expect(model.state.snapshot.dictations.contains { $0.id == recovered && $0.recovered })
        #expect(model.state.arrivals.isEmpty)
    }

    /// A dictation stamped after the clock's last minute tick lands above the now line: the reload moves the clock
    /// before it applies the rows (improve-timeline D2, D13).
    @Test func aMidMinuteDictationLandsAboveNow() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let seconds = Date().timeIntervalSinceReferenceDate
        let minute = Date(timeIntervalSinceReferenceDate: seconds - seconds.truncatingRemainder(dividingBy: 60))
        let wall = WallClock(minute)
        let model = LibraryWindowModel(
            store: store.store, defaults: LibraryTestStore.defaults(), calendar: LibraryFixtures.calendar,
            currentDate: { wall.now })
        _ = try await store.store.insertDictation(
            rawText: "Earlier words.", cleanedText: nil, bundleID: nil, createdAt: minute.addingTimeInterval(-600))
        await model.storeOpened()
        #expect(model.state.clock == minute)

        let fresh = try await store.store.insertDictation(
            rawText: "Book the venue walkthrough.", cleanedText: nil, bundleID: nil,
            createdAt: minute.addingTimeInterval(30))
        wall.now = minute.addingTimeInterval(40)
        await model.reload()
        #expect(model.state.now == wall.now)
        let ids = Self.railEntryIDs(model.state)
        let row = try #require(ids.firstIndex(of: "dictation:\(fresh)"), "\(ids)")
        let now = try #require(ids.firstIndex(of: "now"), "\(ids)")
        #expect(row < now, "\(ids)")
    }

    // MARK: Helpers

    /// The rail's entry ids in drawing order, read by reflection (the entries are internal to HaloUI).
    private static func railEntryIDs(_ state: LibraryWindowState) -> [String] {
        let entries = Mirror(reflecting: state.timelineRail).descendant("entries") as? [Any] ?? []
        return entries.compactMap { Mirror(reflecting: $0).descendant("id") as? String }
    }

    private static func dictation(_ id: String, minutesAgo: Double) -> HaloUI.LibraryItem {
        HaloUI.LibraryItem(
            id: id, title: "Send the deck to Ana", createdAt: LibraryFixtures.now.addingTimeInterval(-minutesAgo * 60),
            kind: .dictation)
    }

    /// The day header the rail gives `item` at the state's clock.
    private static func header(_ item: HaloUI.LibraryItem, _ state: LibraryWindowState) -> String {
        LibraryFormat.dayHeader(item.createdAt, calendar: state.calendar, now: state.now)
    }

    /// The state's internal rebuild counter (improve-timeline D3), read by reflection: AppTests does not import HaloUI
    /// with `@testable`.
    private static func railRevision(_ state: LibraryWindowState) -> Int? {
        Mirror(reflecting: state).children.first { $0.label == "railRevision" }?.value as? Int
    }

    private func modeItem(_ mode: LibraryViewMode) -> NSMenuItem {
        let item = NSMenuItem(
            title: "as \(mode.title)", action: #selector(AppDelegate.showLibraryMode(_:)), keyEquivalent: "")
        item.representedObject = mode.rawValue
        return item
    }

    /// A model on the fixture registry (Notes, Trash) over `store`, loaded, with a test undo manager.
    private func notesModel(_ store: LibraryTestStore) async -> (LibraryWindowModel, UndoManager) {
        let model = LibraryWindowModel(
            store: store.store, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        let undo = UndoManager()
        model.undoManager = { undo }
        await model.storeOpened()
        return (model, undo)
    }
}

/// A temporary store with in-memory keys, opened unless asked not to.
struct LibraryTestStore {
    let support: URL
    let store: LocalStore

    init(keys: any KeyStore = MemoryKeyStore(), open: Bool = true) async throws {
        support = FileManager.default.temporaryDirectory.appending(
            path: "halo-library-\(UUID().uuidString)", directoryHint: .isDirectory)
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        store = LocalStore(root: root, keys: keys)
        if open { try await store.open() }
    }

    func remove() {
        try? FileManager.default.removeItem(at: support)
    }

    static func defaults() -> UserDefaults {
        let name = "io.github.camkeith.halo.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

/// In-memory keys whose first database key read fails, as a locked or unreadable keychain would.
actor FailingOnceKeyStore: KeyStore {
    private let inner = MemoryKeyStore()
    private var failed = false

    struct Unreadable: Error {}

    func databaseKey() async throws -> Data? {
        if !failed {
            failed = true
            throw Unreadable()
        }
        return await inner.databaseKey()
    }

    func audioKey() async throws -> Data? { await inner.audioKey() }
    func recoverySecret() async throws -> Data? { await inner.recoverySecret() }
    func saveDatabaseKey(_ data: Data) async throws { await inner.saveDatabaseKey(data) }
    func saveAudioKey(_ data: Data) async throws { await inner.saveAudioKey(data) }
    func saveRecoverySecret(_ data: Data) async throws { await inner.saveRecoverySecret(data) }
    func removeDatabaseKey() async throws { await inner.removeDatabaseKey() }
    func removeAudioKey() async throws { await inner.removeAudioKey() }
}

/// An injected search whose first call can wait until the test releases it, so it finishes after a newer one.
actor SearchStub {
    private let holdFirst: Bool
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var calls = 0
    private(set) var finished = 0

    init(holdFirst: Bool) {
        self.holdFirst = holdFirst
    }

    nonisolated var search: LibrarySearch {
        { [self] query, _, _, _ in await self.answer(query) }
    }

    func releaseFirst() {
        released = true
        gate?.resume()
        gate = nil
    }

    private func answer(_ query: SearchQuery) async -> SearchResults {
        calls += 1
        let text = query.text
        if holdFirst && calls == 1 && !released {
            await withCheckedContinuation { gate = $0 }
        }
        finished += 1
        let hit = SearchHit(
            id: "\(text)-1", kind: .dictation, title: "\(text) hit",
            createdAt: Date(timeIntervalSince1970: 1_796_396_400), excerpt: nil)
        return SearchResults(groups: [SearchGroup(kind: .dictation, hits: [hit], total: 1)], problems: [])
    }
}

/// Polls `condition` every 20 ms for up to five seconds.
@MainActor func waitUntil(
    timeout: Duration = .seconds(5), sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor () async throws -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("condition not met within \(timeout)", sourceLocation: sourceLocation)
}

/// The wall clock a test moves.
@MainActor private final class WallClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// Set by an observation's `onChange`.
private final class ChangeFlag: Sendable {
    let fired = Atomic<Bool>(false)
}

/// How many times the host was told Dictations is shown.
@MainActor private final class ShownCount {
    var value = 0
}
