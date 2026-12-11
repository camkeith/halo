import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloUI
import Testing

@testable import Halo

/// The live main window model (add-library-views D1, D3, D9, D12, D14, D20): search ordering, menu commands and
/// their validation, Copy, Undo and Redo through the window's undo manager, and the unavailable state. Stores are
/// temporary with `MemoryKeyStore`; defaults use a suite; Copy uses a private pasteboard.
@Suite(.serialized) @MainActor struct LibraryWindowModelTests {
    // MARK: Search (D9)

    @Test func emptySearchNamesTheSelectedLensPreset() async throws {
        let model = LibraryWindowModel(
            store: nil, search: { _, _, _, _ in SearchResults(groups: [], problems: []) },
            defaults: LibraryTestStore.defaults())
        var state = model.state
        state.calendar = PickerRig.calendar
        state.calendar.firstWeekday = 1
        state.fixedNow = PickerRig.date(2026, 12, 5)
        state.destination = .section(.dictations)
        state.lens.rangePreset = .last7Days
        state.lens.query = "pricing"
        model.state = state

        try await waitUntil { model.state.search?.query == "pricing" }
        #expect(model.state.search?.noResult?.sentence == "No matches for 'pricing' in dictations in the last 7 days.")
    }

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

    @Test func libraryFixtureAndTestHostDoNotUseTheSavedWindowFrame() throws {
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        let host = try #require(delegate.mainWindowController)
        #expect(host.window.frameAutosaveName.isEmpty)

        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        #expect(controller.window.frameAutosaveName.isEmpty)
    }

    #if DEBUG
        @Test func seededCustomLensSurvivesAdaptiveLayout() async throws {
            let window = LibraryFixtures.customRange
            defer {
                for child in window.childWindows ?? [] where PickerRig.isPicker(child) { child.close() }
                window.close()
            }
            try await PickerRig.activate(window)
            try await requirePickerCondition("the visible Lens to retain its seeded picker request") {
                window.childWindows?.contains { $0.isVisible && PickerRig.isPicker($0) } == true
            }
        }
    #endif

    @Test func customLensRangeCancelsAppliesAndReturnsFocus() async throws {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        model.state = LibraryFixtures.state(registry: .shipping)
        model.state.fixedNow = PickerRig.now
        model.state.calendar = PickerRig.calendar
        let controller = MainWindowController(model: model)
        let window = controller.window
        defer { window.close() }
        try await PickerRig.activate(window)
        let table = try #require(collectionTable(in: window))
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled
        let last7Days = DateInterval(start: PickerRig.date(2026, 12, 1), end: PickerRig.date(2026, 12, 8))
        let last30Days = DateInterval(start: PickerRig.date(2026, 11, 8), end: PickerRig.date(2026, 12, 8))

        for key in [Key.escape, .returnKey] {
            try #require(window.makeFirstResponder(table))
            let previous = try #require(NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol)
            let picker = try await openCustomLensRange(in: window, model: model, label: "All time")
            if case .escape = key {
                for character in "Dec 2 to 4" { NSApp.sendEvent(Key.character(String(character)).event(in: picker)) }
                try await requirePickerCondition("the edited range preview") {
                    AXItem.picker(in: picker).items.contains {
                        $0.id == DatePickerIdentifier.apply && $0.label == "Apply Dec 2 to 4"
                    }
                }
            }
            NSApp.sendEvent(key.event(in: picker))
            let label: String
            if case .escape = key {
                try await requirePickerCondition("the picker to close without applying") {
                    window.isKeyWindow && !picker.isVisible && !model.state.isRangePickerOpen
                }
                #expect(model.state.effectiveLens.range == nil)
                #expect(model.state.lens.rangePreset == nil)
                label = "All time"
            } else {
                try await requirePickerCondition("Return to commit the exact default range") {
                    window.isKeyWindow && !picker.isVisible && !model.state.isRangePickerOpen
                        && model.state.lens.rangePreset == .last7Days && model.state.effectiveLens.range == last7Days
                }
                label = "Last 7 days"
            }
            try await requirePickerCondition("the range menu to read \(label)") {
                self.lensRangeButton(in: window, titled: label) != nil
            }
            try expectLensRangeFocus(
                in: window, label: label, fullKeyboardAccess: fullKeyboardAccess, previous: previous)
        }

        let fixedRange = DateInterval(start: PickerRig.date(2026, 12, 2), end: PickerRig.date(2026, 12, 5))
        let fixedLabel = "Dec 2 to 4"
        try #require(window.makeFirstResponder(table))
        let beforeTyping = try #require(NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol)
        let typedPicker = try await openCustomLensRange(in: window, model: model, label: "Last 7 days")
        for character in fixedLabel { NSApp.sendEvent(Key.character(String(character)).event(in: typedPicker)) }
        try await requirePickerCondition("the typed fixed range preview") {
            AXItem.picker(in: typedPicker).items.contains {
                $0.id == DatePickerIdentifier.apply && $0.label == "Apply Dec 2 to 4"
            }
        }
        NSApp.sendEvent(Key.returnKey.event(in: typedPicker))
        try await requirePickerCondition("Return to commit the typed range with an exclusive end") {
            window.isKeyWindow && !typedPicker.isVisible && !model.state.isRangePickerOpen
                && model.state.lens.rangePreset == nil && model.state.effectiveLens.range == fixedRange
                && self.lensRangeButton(in: window, titled: fixedLabel) != nil
        }
        try expectLensRangeFocus(
            in: window, label: fixedLabel, fullKeyboardAccess: fullKeyboardAccess, previous: beforeTyping)

        try #require(window.makeFirstResponder(table))
        let previous = try #require(NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol)
        let picker = try await openCustomLensRange(in: window, model: model, label: fixedLabel, marked: "Custom…")
        let chipID = "date-picker-chip-last-30-days"
        try await requirePickerCondition("a visible Last 30 days chip") {
            AXItem.picker(in: picker).items.contains { $0.id == chipID && !$0.frame.isEmpty }
        }
        let chip = try #require(AXItem.picker(in: picker).items.first { $0.id == chipID && !$0.frame.isEmpty })
        let point = picker.convertPoint(fromScreen: NSPoint(x: chip.frame.midX, y: chip.frame.midY))
        try await PickerRig.clickInside(picker, at: point)
        try await requirePickerCondition("the chip click to close the picker") {
            !picker.isVisible && !model.state.isRangePickerOpen
        }
        try await requirePickerCondition("one chip click to commit the exact Last 30 days range") {
            window.isKeyWindow && model.state.lens.rangePreset == .last30Days
                && model.state.effectiveLens.range == last30Days
        }
        let label = "Last 30 days"
        try await requirePickerCondition("the range menu to read \(label)") {
            self.lensRangeButton(in: window, titled: label) != nil
        }
        try expectLensRangeFocus(in: window, label: label, fullKeyboardAccess: fullKeyboardAccess, previous: previous)

        let range = try #require(lensRangeButton(in: window, titled: label))
        #expect(trackLensRangeMenu(range) == [label])
    }

    private func expectLensRangeFocus(
        in window: NSWindow, label: String, fullKeyboardAccess: Bool, previous: any NSAccessibilityProtocol
    ) throws {
        let focused = try #require(NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol)
        if fullKeyboardAccess {
            #expect(focused.accessibilityLabel() == label)
            #expect(focused.accessibilityIdentifier() == "library-lens-range")
        } else {
            #expect(focused.isEqual(previous), "\(responderReport(window))")
        }
    }

    private func openCustomLensRange(
        in window: NSWindow, model: LibraryWindowModel, label: String, marked: String? = nil
    ) async throws -> NSWindow {
        let range = try #require(lensRangeButton(in: window, titled: label))
        let anchor = window.convertToScreen(range.convert(range.bounds, to: nil))
        let checkedBeforeOpening = try #require(
            trackLensRangeMenu(range, choosing: "Custom…"), "range menu did not track")
        try #require(checkedBeforeOpening == [marked ?? label])
        try await requirePickerCondition("Custom… to request presentation") { model.state.isRangePickerOpen }
        func keyPicker() -> NSWindow? {
            window.childWindows?.first { $0.isVisible && $0.isKeyWindow && PickerRig.isPicker($0) }
        }
        // AppKit can report both the library and its transient child as key; inspect the host's child directly.
        try await requirePickerCondition("Custom… to open a key picker") { keyPicker() != nil }
        let picker = try #require(keyPicker())
        try await requirePickerCondition("the range picker's typed line to own focus (\(responderReport(picker)))") {
            guard picker.isKeyWindow, let field = editedField(picker),
                let focused = NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol,
                focused.accessibilityRole() == .textField
            else { return false }
            if focused.accessibilityIdentifier() == DatePickerIdentifier.typedLine { return true }
            // AppKit can expose the native field's cell rather than SwiftUI's labeled AX element.
            // Match the actual editor's owner, then identify the range field by its prompt, not its position.
            return (focused.isEqual(field) || focused.isEqual(field.cell))
                && field.placeholderString == "Type a range, like last 2 weeks"
        }
        #expect(picker.frame.minX < anchor.midX && anchor.midX < picker.frame.maxX)
        #expect(min(abs(picker.frame.maxY - anchor.minY), abs(picker.frame.minY - anchor.maxY)) < 24)
        return picker
    }

    @discardableResult
    private func trackLensRangeMenu(_ range: NSPopUpButton, choosing title: String? = nil) -> [String]? {
        let selection = MenuSelection()
        // SwiftUI builds the native menu on tracking, not when it creates the pop-up button.
        let tracking = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            let tracked = MainActorMenu(menu)
            MainActor.assumeIsolated {
                guard tracked.value.indexOfItem(withTitle: "Custom…") >= 0 else { return }
                let index = title.map { tracked.value.indexOfItem(withTitle: $0) } ?? -1
                // SwiftUI can expose the checkmark as an item image rather than a native on state.
                selection.markedTitles = tracked.value.items.filter { $0.image != nil || $0.state == .on }.map(\.title)
                RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                    MainActor.assumeIsolated {
                        tracked.value.cancelTracking()
                        if index >= 0 { tracked.value.performActionForItem(at: index) }
                    }
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(tracking) }
        range.performClick(nil)

        return selection.markedTitles
    }

    @MainActor private final class MenuSelection {
        var markedTitles: [String]?

    }

    private func lensRangeButton(in window: NSWindow, titled title: String) -> NSPopUpButton? {
        // The SwiftUI menu has a native button even when the hosting view exposes no AX descendants.
        window.contentView.flatMap { content in
            allViews(in: content).compactMap { $0 as? NSPopUpButton }.first { $0.title == title }
        }
    }

    // The observer and the tracking-mode callback both execute on the main thread.
    private struct MainActorMenu: @unchecked Sendable {
        let value: NSMenu
        init(_ value: NSMenu) { self.value = value }
    }

    @Test func modeNotInSectionIsDisabled() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        model.perform(.section(.dictations))
        #expect(!controller.validateMenuItem(modeItem(.calendar)))
        #expect(controller.validateMenuItem(modeItem(.list)))
        model.perform(.section(.home))
        #expect(!controller.validateMenuItem(modeItem(.calendar)))
        #expect(controller.validateMenuItem(modeItem(.timeline)))
        // Calendar draws its own views and offers no library mode (add-calendar-views D2).
        model.perform(.section(.calendar))
        for mode in LibraryViewMode.allCases { #expect(!controller.validateMenuItem(modeItem(mode))) }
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

    @Test(arguments: [LibraryViewMode.timeline, .list])
    func homeDictationTableWiresPrimaryClickAndKeepsKeyboardNavigation(mode: LibraryViewMode) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await fixture.store.insertDictation(
            rawText: "Open this dictation from Home.", cleanedText: nil, bundleID: nil, createdAt: .now)
        let dictations = await DictationsModelTests().makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        let model = LibraryWindowModel(store: fixture.store, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        model.state.setMode(mode)
        let controller = MainWindowController(model: model, dictations: dictations)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        NSApp.activate()
        controller.show()

        let rowIndex = mode == .timeline ? 2 : 0
        let primaryClick = NSSelectorFromString("didClick:")
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let table = collectionTable(in: window), table.numberOfRows == rowIndex + 1,
                table.rowView(atRow: rowIndex, makeIfNecessary: false)?.window === window
            else { return false }
            return table.action == primaryClick
        }
        let table = try #require(collectionTable(in: window))
        #expect(table.action == primaryClick)
        #expect((table.target as? NSObject)?.responds(to: primaryClick) == true)
        try #require(window.makeFirstResponder(table))
        let rowID = LibraryWindowState.rowID(.dictation, id)
        table.selectRowIndexes(IndexSet(integer: rowIndex), byExtendingSelection: false)
        try await waitUntil { model.state.selection == [rowID] }

        window.sendEvent(Key.returnKey.event(in: window))
        let openedRoute = LibraryRoute.item(.dictation, id)
        try await waitUntil { model.state.path == [openedRoute] && dictations.state.detail?.id == id }
        try #require(model.state.path == [openedRoute])
        #expect(model.state.destination == .section(.home))
        controller.perform(.back)
        #expect(model.state.path.isEmpty)
        #expect(model.state.destination == .section(.home))
        #expect(model.state.selection == [rowID])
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
        // The Timeline draws newest first, so the newer row comes first.
        #expect(model.state.selectedDictationIDs == [newer, older])
        await model.copyDictations(model.state.selectedDictationIDs)
        #expect(pasteboard.string(forType: .string) == "Book the venue walkthrough.\n\nSend the deck to Ana.")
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

    // MARK: Helpers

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

/// How many times the host was told Dictations is shown.
@MainActor private final class ShownCount {
    var value = 0
}
