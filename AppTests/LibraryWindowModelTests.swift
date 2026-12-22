import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo
@testable import HaloData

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
                in: window, label: label, fullKeyboardAccess: fullKeyboardAccess, previous: table)
        }

        let fixedRange = DateInterval(start: PickerRig.date(2026, 12, 2), end: PickerRig.date(2026, 12, 5))
        let fixedLabel = "Dec 2 to 4"
        try #require(window.makeFirstResponder(table))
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
            in: window, label: fixedLabel, fullKeyboardAccess: fullKeyboardAccess, previous: table)

        try #require(window.makeFirstResponder(table))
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
        try expectLensRangeFocus(in: window, label: label, fullKeyboardAccess: fullKeyboardAccess, previous: table)

        let range = try #require(lensRangeButton(in: window, titled: label))
        #expect(trackLensRangeMenu(range) == [label])
    }

    private func expectLensRangeFocus(
        in window: NSWindow, label: String, fullKeyboardAccess: Bool, previous: NSTableView
    ) throws {
        if fullKeyboardAccess {
            let focused = try #require(NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol)
            #expect(focused.accessibilityLabel() == label)
            #expect(focused.accessibilityIdentifier() == "library-lens-range")
        } else {
            // The rail moves VoiceOver to its now line as the range changes, so the keyboard's own focus is compared.
            #expect(window.firstResponder === previous, "\(responderReport(window))")
        }
    }

    private func openCustomLensRange(
        in window: NSWindow, model: LibraryWindowModel, label: String, marked: String? = nil
    ) async throws -> NSWindow {
        let range = try #require(lensRangeButton(in: window, titled: label))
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
        try await requirePickerCondition(
            "the range picker's typed line to own focus (\(responderReport(picker)); AX \(focusReport(picker)))"
        ) {
            guard picker.isKeyWindow, let field = editedField(picker),
                let focused = NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol
            else { return false }
            // The AX focus can name an element inside the typed line, such as its field editor, rather than the line.
            if focusedAncestorIdentifiers(focused).contains(DatePickerIdentifier.typedLine) { return true }
            guard Self.prompt(of: field) == "Type a range, like last 2 weeks" else { return false }
            if focused.isEqual(picker.firstResponder) { return true }
            guard focused.accessibilityRole() == .textField else { return false }
            // AppKit can expose the native field's cell rather than SwiftUI's labeled AX element.
            // Match the actual editor's owner, then identify the range field by its prompt, not its position.
            return focused.isEqual(field) || focused.isEqual(field.cell) || (focused as? NSCell)?.controlView === field
        }
        // Measured now: a range that just changed can still be moving Home's header, and the Lens bar with it.
        let button = try #require(lensRangeButton(in: window, titled: label))
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        #expect(picker.frame.minX < anchor.midX && anchor.midX < picker.frame.maxX)
        #expect(min(abs(picker.frame.maxY - anchor.minY), abs(picker.frame.minY - anchor.maxY)) < 24)
        return picker
    }

    /// The identifiers of the focused element and its first AX ancestors, nearest first.
    private func focusedAncestorIdentifiers(_ focused: any NSAccessibilityProtocol) -> [String] {
        var ids: [String] = []
        var element: (any NSAccessibilityProtocol)? = focused
        for _ in 0..<4 {
            guard let current = element else { break }
            if let id = current.accessibilityIdentifier(), !id.isEmpty { ids.append(id) }
            element = current.accessibilityParent() as? any NSAccessibilityProtocol
        }
        return ids
    }

    /// A field's prompt, whether AppKit holds it as a plain or an attributed placeholder.
    private static func prompt(of field: NSTextField) -> String? {
        field.placeholderString ?? field.placeholderAttributedString?.string
    }

    /// The focused AX element and its first ancestors as type, role and identifier, for a failure message.
    private func focusReport(_ picker: NSWindow) -> String {
        let field = editedField(picker)
        let cell = NSApp.accessibilityFocusedUIElement as? NSCell
        var parts: [String] = [
            "field prompt \(field.flatMap(Self.prompt(of:)) ?? "nil"), cell of field \(cell?.controlView === field)"
        ]
        var element = NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol
        for _ in 0..<4 {
            guard let current = element else { break }
            let role = current.accessibilityRole()?.rawValue ?? "nil"
            parts.append("\(type(of: current)) \(role) \(current.accessibilityIdentifier() ?? "nil")")
            element = current.accessibilityParent() as? any NSAccessibilityProtocol
        }
        return parts.joined(separator: " < ")
    }

    @discardableResult
    func trackLensRangeMenu(_ range: NSPopUpButton, choosing title: String? = nil) -> [String]? {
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

    func lensRangeButton(in window: NSWindow, titled title: String) -> NSPopUpButton? {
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

    @Test func moveToTrashActsOnTheOpenChat() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let now = Date()
        let draft = AskThread.start(text: "A fixture question", lookIn: AskScope(shipped: [.chats]), at: now)
        let version = try #require(draft.selectedPath().first)
        let chat = try await fixture.store.createConversation(firstVersion: version, attachments: [], at: now)
        let model = LibraryWindowModel(store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        model.state.select(.section(.ask))
        model.state.open(.item(.chat, chat))
        model.host.dictationsSelection = { _ in "stale" }
        let item = NSMenuItem(
            title: "Move to Trash", action: #selector(AppDelegate.moveLibraryItemsToTrash(_:)), keyEquivalent: "")
        #expect(model.validate(item, editingText: false))
        #expect(!model.validate(item, editingText: true))
        model.perform(.moveToTrash)
        try await waitUntil { model.state.trash.map(\.id) == [chat] }
        #expect(model.state.path.isEmpty)
        #expect(!model.validate(item, editingText: false))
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
        controller.show()

        // The rail (improve-timeline) draws Today's header, the row, then the now line and the runway.
        let rowIndex = mode == .timeline ? 1 : 0
        let rowCount = mode == .timeline ? 4 : 1
        let primaryClick = NSSelectorFromString("didClick:")
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let table = collectionTable(in: window), table.numberOfRows == rowCount,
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
        let copyClock = TestClock()
        let model = LibraryWindowModel(
            store: store.store, defaults: LibraryTestStore.defaults(), pasteboard: pasteboard,
            calendar: LibraryFixtures.calendar, copyClock: copyClock)
        var announced: [String] = []
        model.announce = { announced.append($0) }
        await model.storeOpened()
        #expect(model.state.load == .ready)
        // Home opens on the Overview, which has no rows to select (add-home-dashboard D3).
        model.state.setMode(.timeline)

        let selected: Set<String> = [
            LibraryWindowState.rowID(.dictation, older), LibraryWindowState.rowID(.dictation, newer),
        ]
        model.state.selection = selected
        // The Timeline draws in chronological order (improve-timeline D2), so the older row comes first.
        #expect(model.state.selectedDictationIDs == [older, newer])
        await model.copyDictations(model.state.selectedDictationIDs)
        #expect(pasteboard.string(forType: .string) == "Send the deck to Ana.\n\nBook the venue walkthrough.")
        #expect(announced == ["Copied 2 dictations"])
        #expect(
            model.state.copied == [
                LibraryWindowState.rowID(.dictation, newer), LibraryWindowState.rowID(.dictation, older),
            ])

        try await waitUntil { copyClock.sleepers == 2 }
        copyClock.advance(by: .seconds(1))
        let missing = UUID().uuidString.lowercased()
        await model.copyDictations([newer, missing])
        #expect(pasteboard.string(forType: .string) == "Book the venue walkthrough.")
        #expect(announced == ["Copied 2 dictations", "Copied"])
        #expect(model.state.selection == selected && model.state.copied == selected)
        try await waitUntil { copyClock.sleepers == 2 }
        await model.copyDictations([missing])
        #expect(announced == ["Copied 2 dictations", "Copied"])
        copyClock.advance(by: .seconds(1))
        try await waitUntil { model.state.copied == [LibraryWindowState.rowID(.dictation, newer)] }
        copyClock.advance(by: .seconds(1))
        try await waitUntil { model.state.copied.isEmpty }
        #expect(model.state.selection == selected)
    }

    @Test func copyingAnotherRowKeepsEachConfirmationUntilItsOwnDeadline() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let first = try await fixture.store.insertDictation(
            rawText: "First", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let second = try await fixture.store.insertDictation(
            rawText: "Second", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let board = NSPasteboard(name: .init("halo-library-copy-overlap-\(UUID())"))
        defer { board.releaseGlobally() }
        let clock = TestClock()
        let model = LibraryWindowModel(
            store: fixture.store, defaults: LibraryTestStore.defaults(), pasteboard: board, copyClock: clock)
        model.announce = { _ in }
        await model.storeOpened()
        let firstRow = LibraryWindowState.rowID(.dictation, first)
        let secondRow = LibraryWindowState.rowID(.dictation, second)
        model.state.selection = [firstRow]
        await model.copyDictations([first])
        try await waitUntil { clock.sleepers == 1 }
        clock.advance(by: .seconds(1))
        await model.copyDictations([second])
        #expect(model.state.copied == [firstRow, secondRow])
        #expect(model.state.selection == [firstRow])
        #expect(board.string(forType: .string) == "Second")
        try await waitUntil { clock.sleepers == 2 }
        clock.advance(by: .seconds(1))
        try await waitUntil { model.state.copied == [secondRow] }
        clock.advance(by: .seconds(1))
        try await waitUntil { model.state.copied.isEmpty }
        #expect(model.state.selection == [firstRow])
    }

    @Test func homeAndSearchCopyOnlyRowsWithStoredText() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let legacy = try await store.insertDictation(rawText: " \n", cleanedText: nil, bundleID: nil, createdAt: now)
        let second = try await store.insertDictation(
            rawText: "Second", cleanedText: nil, bundleID: nil, createdAt: now.addingTimeInterval(-2))
        let audio = try await DictationsModelTests().untranscribed(store, at: now.addingTimeInterval(-1))
        let payload = "\nDictation  "
        let text = try await store.insertDictation(rawText: payload, cleanedText: "\t", bundleID: nil, createdAt: now)
        let board = NSPasteboard(name: .init("halo-library-availability-\(UUID())"))
        defer { board.releaseGlobally() }
        let model = LibraryWindowModel(store: store, defaults: LibraryTestStore.defaults(), pasteboard: board)
        var announcements: [String] = []
        model.announce = { announcements.append($0) }
        await model.storeOpened()
        model.state.setMode(.timeline)
        // The Timeline rail draws oldest first (improve-timeline D2); its rows take Copy from the snapshot's items.
        let timeline = model.state.timelineRail.rowIDs.compactMap(LibraryWindowState.route(rowID:)).compactMap {
            route -> String? in
            guard case .item(.dictation, let id) = route else { return nil }
            return id
        }
        #expect(Set(timeline) == [legacy, audio, text, second])
        let copyable = Set(model.state.snapshot.dictations.filter(\.hasCopyText).map(\.id))
        #expect(timeline.filter(copyable.contains) == [second, text])
        #expect(model.state.listRows.filter(\.hasCopyText).map(\.itemID) == [text, second])

        let textRow = LibraryWindowState.rowID(.dictation, text)
        let audioRows = Set([legacy, audio].map { LibraryWindowState.rowID(.dictation, $0) })
        model.state.selection = audioRows
        #expect(model.state.selectedDictationIDs.isEmpty)
        let originalCount = board.changeCount
        await model.copyDictations([audio, legacy])
        #expect(board.changeCount == originalCount)
        #expect(announcements.isEmpty)
        #expect(model.state.copied.isEmpty)

        model.state.lens.query = "type:dictation"
        try await waitUntil { model.state.search?.query == "type:dictation" }
        let searchRows = try #require(model.state.search?.groups.first?.rows)
        #expect(Set(searchRows.map(\.itemID)) == [legacy, audio, text, second])
        #expect(
            searchRows.filter { model.state.item($0.kind, $0.itemID)?.hasCopyText == true }.map(\.itemID) == [
                text, second,
            ])
        let secondRow = LibraryWindowState.rowID(.dictation, second)
        model.state.selection = audioRows.union([textRow, secondRow])
        #expect(model.state.selectedDictationIDs == [text, second])
        await model.copyDictations([legacy, text, audio, second])
        #expect(board.string(forType: .string) == payload + "\n\nSecond")
        #expect(model.state.copied == [textRow, secondRow])
        #expect(announcements == ["Copied 2 dictations"])

        try await store.deleteDictation(id: second)
        await model.copyDictations([second])
        #expect(announcements == ["Copied 2 dictations"])
        await model.reload()
        try await waitUntil { model.state.search?.groups.first?.rows.count == 3 }
        #expect(model.state.selectedDictationIDs == [text])
    }

    @Test func refusedRowCopyDoesNotConfirm() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let id = try await store.store.insertDictation(
            rawText: "verse to copy", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let model = LibraryWindowModel(
            store: store.store, defaults: LibraryTestStore.defaults(),
            pasteboard: DictationsModelTests.RefusingPasteboard(), calendar: LibraryFixtures.calendar)
        var announced: [String] = []
        model.announce = { announced.append($0) }
        await model.storeOpened()
        try #require(model.state.load == .ready)

        await model.copyDictations([id])
        #expect(model.state.copied.isEmpty)
        #expect(announced.isEmpty)
    }

    // MARK: Undo and Redo (D12)

    @Test func undoMoveToTrash() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Q1 planning", body: "Goals", createdAt: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)

        model.moveToTrash([LibraryWindowState.rowID(.note, note)])
        try await waitUntil { undo.canUndo }
        #expect(undo.undoActionName == "Move to Trash")
        #expect(try await store.store.trashRows().map(\.id) == [note])

        undo.undo()
        try await waitUntil { try await store.store.trashRows().isEmpty }
        try await waitUntil { model.state.snapshot.notes.map(\.id) == [note] }
    }

    // MARK: Trash everywhere (add-trash-everywhere)

    /// The shipping build: a dictation moved to Trash leaves the rows, Trash lists it by kind, the notice offers
    /// Undo, and the notice's Undo puts it back (removing Edit › Undo Move to Trash) and leaves Undo Put Back.
    @Test func dictationMoveToTrashShowsTheNoticeAndItsUndoPutsItBack() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let id = try await store.store.insertDictation(
            rawText: "call the bank", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let model = LibraryWindowModel(
            store: store.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        let undo = UndoManager()
        model.undoManager = { undo }
        final class Changes { var count = 0 }
        let changes = Changes()
        model.host.dictationsChanged = { changes.count += 1 }
        await model.storeOpened()
        #expect(!model.state.showsTrash)

        model.moveToTrash([LibraryWindowState.rowID(.dictation, id)])
        try await waitUntil { model.state.trash.map(\.id) == [id] && model.state.trashNotice != nil }
        #expect(model.state.trash.first?.kind == .dictation)
        #expect(model.state.snapshot.dictations.isEmpty)
        #expect(model.state.showsTrash)
        #expect(model.state.trashNotice?.text == "Moved to Trash")
        #expect(undo.undoActionName == "Move to Trash")
        #expect(changes.count >= 1)

        model.undoNotice()
        #expect(model.state.trashNotice == nil)
        try await waitUntil { model.state.trash.isEmpty && model.state.snapshot.dictations.map(\.id) == [id] }
        try await waitUntil { undo.canUndo && undo.undoActionName == "Put Back" }
        undo.undo()
        try await waitUntil { model.state.trash.map(\.id) == [id] }
    }

    /// Edit › Undo of a Move to Trash clears the notice, so its button never reverts the change twice.
    @Test func editUndoClearsTheNotice() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let id = try await store.store.insertDictation(
            rawText: "draft", cleanedText: nil, bundleID: nil, createdAt: LibraryFixtures.now)
        let model = LibraryWindowModel(store: store.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        let undo = UndoManager()
        model.undoManager = { undo }
        await model.storeOpened()
        model.moveToTrash([LibraryWindowState.rowID(.dictation, id)])
        try await waitUntil { model.state.trashNotice != nil && undo.canUndo }
        undo.undo()
        #expect(model.state.trashNotice == nil)
        try await waitUntil { model.state.trash.isEmpty }
        model.undoNotice()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.state.alert == nil)
        #expect(model.state.snapshot.dictations.map(\.id) == [id])
    }

    /// Put Back, Delete Now and Delete Immediately by row id for dictations; Delete Immediately erases from the
    /// collection with no Undo.
    @Test func dictationTrashActionsByRowID() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let now = LibraryFixtures.now
        let back = try await store.store.insertDictation(
            rawText: "put back", cleanedText: nil, bundleID: nil, createdAt: now)
        let gone = try await store.store.insertDictation(
            rawText: "delete now", cleanedText: nil, bundleID: nil, createdAt: now.addingTimeInterval(1))
        let erased = try await store.store.insertDictation(
            rawText: "erase", cleanedText: nil, bundleID: nil, createdAt: now.addingTimeInterval(2))
        try await store.store.trashDictations(ids: [back, gone], at: now)
        let model = LibraryWindowModel(store: store.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        let undo = UndoManager()
        model.undoManager = { undo }
        await model.storeOpened()
        #expect(Set(model.state.trash.map(\.id)) == [back, gone])

        model.restore([LibraryWindowState.rowID(.dictation, back)])
        try await waitUntil { model.state.trash.map(\.id) == [gone] }
        #expect(undo.undoActionName == "Put Back")
        model.makeActions().deleteNow(LibraryWindowState.rowID(.dictation, gone))
        try await waitUntil { model.state.trash.isEmpty }
        #expect(try await store.store.dictation(id: gone) == nil)

        model.state.select(.section(.dictations))
        model.state.alert = .deleteImmediately(rowIDs: [LibraryWindowState.rowID(.dictation, erased)])
        model.makeActions().deleteImmediately([LibraryWindowState.rowID(.dictation, erased)])
        try await waitUntil { !model.state.snapshot.dictations.contains { $0.id == erased } }
        #expect(try await store.store.dictation(id: erased) == nil)
        #expect(try await store.store.trashRows().isEmpty)
        #expect(undo.undoActionName == "Put Back")
    }

    /// File › Move to Trash acts on the shown dictation, else the Dictations list's selection.
    @Test func deletionTargetsFollowTheShownOrSelectedDictation() async throws {
        let model = LibraryWindowModel(store: nil, registry: .shipping, defaults: LibraryTestStore.defaults())
        model.state.ownedSections = [.dictations]
        model.host.dictationsSelection = { range in range == nil ? "picked" : nil }
        #expect(model.deletionTargets.isEmpty)
        model.state.select(.section(.dictations))
        #expect(model.deletionTargets == ["dictation:picked"])
        model.state.lens.range = DateInterval(start: LibraryFixtures.now, duration: 60)
        #expect(model.deletionTargets.isEmpty)
        model.perform(.deleteImmediately)
        #expect(model.state.alert == nil)
        model.state.lens.range = nil
        model.perform(.deleteImmediately)
        #expect(model.state.alert == .deleteImmediately(rowIDs: ["dictation:picked"]))
        #expect(model.deletionTargets.isEmpty)
        model.state.alert = nil
        model.state.overlay = .palette
        #expect(model.deletionTargets.isEmpty)
        model.state.overlay = nil
        model.state.setMode(.list)
        #expect(model.deletionTargets.isEmpty)
        model.state.setMode(.timeline)
        model.state.open(.item(.dictation, "shown"))
        #expect(model.deletionTargets == ["dictation:shown"])
        model.state.path = []
        model.state.select(.section(.trash))
        #expect(model.deletionTargets.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func groupedUndoOrRedoStopsAtAThrownWrite(isRedo: Bool, partiallyApplied: Bool) async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = LibraryFixtures.now
        let untouched = try await store.insertNote(title: "Untouched fixture", body: "", createdAt: now)
        let blocked = try await store.insertNote(title: "Blocked fixture", body: "", createdAt: now)
        let completed = try await store.insertNote(title: "Completed fixture", body: "", createdAt: now)
        let allNotes: Set<String> = [untouched, blocked, completed]
        let model = LibraryWindowModel(
            store: store, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: model)
        let window = try #require(controller.window as? ToastContentWindow)
        let undo = try #require(window.undoManager)
        var announcements: [String] = []
        let center = NoticeCenter(
            .init(clock: { 10 }, announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        let router = AppNotificationToasts(keyWindow: { window })
        defer {
            window.close()
            withExtendedLifetime(router) {}
        }
        center.toast = router
        model.host.postOutcome = { center.post(NoticeCatalog.library($0)) }
        await model.storeOpened()

        // Undo processes the original group in reverse. Its inverse reverses that order again on Redo.
        let revertOrder = partiallyApplied ? [completed, blocked, untouched] : [blocked, completed, untouched]
        model.moveToTrash(
            (isRedo ? revertOrder : Array(revertOrder.reversed())).map { LibraryWindowState.rowID(.note, $0) })
        try await waitUntil { undo.canUndo && Set(model.state.trash.map(\.id)) == allNotes }
        if isRedo {
            undo.undo()
            try await waitUntil { undo.canRedo && Set(model.state.snapshot.notes.map(\.id)) == allNotes }
        }

        try await store.withWrite { db in
            try db.execute(
                sql: """
                    CREATE TEMP TRIGGER refuse_grouped_revert BEFORE UPDATE OF trashed_at ON note
                    WHEN OLD.title = 'Blocked fixture' AND NEW.trashed_at IS \(isRedo ? "NOT " : "")NULL
                    BEGIN SELECT RAISE(ABORT, 'fixture failure'); END
                    """)
        }
        if isRedo { undo.redo() } else { undo.undo() }

        let changed: Set<String> = partiallyApplied ? [completed] : []
        let expectedTrash = isRedo ? changed : allNotes.subtracting(changed)
        let expectedNotes = allNotes.subtracting(expectedTrash)
        try await waitUntil {
            Set(model.state.trash.map(\.id)) == expectedTrash
                && Set(model.state.snapshot.notes.map(\.id)) == expectedNotes
                && !announcements.isEmpty
        }
        let shown = try #require(center.queue.visible)
        let title = isRedo ? "Redo stopped" : "Undo stopped"
        #expect(shown.notice.title == title)
        #expect(shown.notice.action == nil)
        #expect(window.toastPresentation.item != nil)
        #expect(model.state.alert == nil)
        let inverse = isRedo ? "Undo" : "Redo"
        let message =
            partiallyApplied
            ? "\(inverse) is available for the steps Halo completed."
            : "This attempt added no \(inverse) command."
        #expect(shown.notice.detail == message)
        #expect(announcements == ["\(title) \(message)"])
        #expect(Set(try await store.trashRows().map(\.id)) == expectedTrash)
        #expect(Set(try await store.libraryRows(.note).map(\.id)) == expectedNotes)
        let inverseAvailable = isRedo ? undo.canUndo : undo.canRedo
        try #require(inverseAvailable == partiallyApplied)
        center.closeCard(presentationID: shown.presentationID, surface: shown.surface)
        #expect(window.toastPresentation.item == nil)
        if partiallyApplied {
            // Remove the failure injection before exercising the reciprocal action.
            try await store.withWrite { db in try db.execute(sql: "DROP TRIGGER refuse_grouped_revert") }
            if isRedo { undo.undo() } else { undo.redo() }
            let originalTrash = isRedo ? Set<String>() : allNotes
            try await waitUntil { Set(model.state.trash.map(\.id)) == originalTrash }
            #expect(Set(try await store.trashRows().map(\.id)) == originalTrash)
            #expect(Set(model.state.snapshot.notes.map(\.id)) == allNotes.subtracting(originalTrash))
            #expect(window.toastPresentation.item == nil)
            #expect(model.state.alert == nil)
            #expect(announcements.count == 1)
        }
        await store.close()
    }

    @Test func groupedUndoReportsRedoAfterKeepingAnAlreadyRestoredNote() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = LibraryFixtures.now
        let blocked = try await store.insertNote(title: "Blocked fixture", body: "", createdAt: now)
        let kept = try await store.insertNote(title: "Kept fixture", body: "", createdAt: now)
        let model = LibraryWindowModel(
            store: store, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: model)
        let window = try #require(controller.window as? ToastContentWindow)
        let undo = try #require(window.undoManager)
        var announcements: [String] = []
        let center = NoticeCenter(
            .init(clock: { 10 }, announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        let router = AppNotificationToasts(keyWindow: { window })
        defer {
            window.close()
            withExtendedLifetime(router) {}
        }
        center.toast = router
        model.host.postOutcome = { center.post(NoticeCatalog.library($0)) }
        await model.storeOpened()

        model.moveToTrash([blocked, kept].map { LibraryWindowState.rowID(.note, $0) })
        try await waitUntil { undo.canUndo && Set(model.state.trash.map(\.id)) == [blocked, kept] }
        try await store.restoreNote(id: kept, at: now)
        await model.reload()
        #expect(model.state.snapshot.notes.map(\.id) == [kept])
        #expect(model.state.trash.map(\.id) == [blocked])

        try await store.withWrite { db in
            try db.execute(
                sql: """
                    CREATE TEMP TRIGGER refuse_grouped_revert BEFORE UPDATE OF trashed_at ON note
                    WHEN OLD.title = 'Blocked fixture' AND NEW.trashed_at IS NULL
                    BEGIN SELECT RAISE(ABORT, 'fixture failure'); END
                    """)
        }
        undo.undo()
        try await waitUntil { !announcements.isEmpty }
        let shown = try #require(center.queue.visible)
        #expect(shown.notice.title == "Undo stopped")
        #expect(shown.notice.detail == "Redo is available for the steps Halo completed.")
        #expect(announcements == ["Undo stopped Redo is available for the steps Halo completed."])
        #expect(window.toastPresentation.item != nil)
        #expect(model.state.alert == nil)
        #expect(undo.canRedo && undo.redoActionName == "Move to Trash")
        #expect(model.state.snapshot.notes.map(\.id) == [kept])
        #expect(model.state.trash.map(\.id) == [blocked])
        #expect(try await store.libraryRows(.note).map(\.id) == [kept])
        #expect(try await store.trashRows().map(\.id) == [blocked])
        await store.close()
    }

    @Test func staleTrashConfirmationReloadsAndKeepsTheRestoredNote() async throws {
        let keys = MemoryKeyStore()
        let fixture = try await LibraryTestStore(keys: keys)
        defer { fixture.remove() }
        let root = StoreLocation.root(
            applicationSupport: fixture.support, bundleIdentifier: "io.github.camkeith.halo.dev")
        let peer = LocalStore(root: root, keys: keys)
        try await peer.open()
        let note = try await fixture.store.insertNote(
            title: "Restored roadmap", body: "Plans", createdAt: LibraryFixtures.now)
        try await fixture.store.trashNote(id: note, at: LibraryFixtures.now)
        let (model, _) = await notesModel(fixture)
        #expect(model.state.trash.map(\.id) == [note])

        try await peer.restoreNote(id: note, at: LibraryFixtures.now.addingTimeInterval(1))
        await peer.close()
        #expect(model.state.trash.map(\.id) == [note])
        model.makeActions().deleteNow(LibraryWindowState.rowID(.note, note))

        try await waitUntil {
            model.state.trash.isEmpty && model.state.snapshot.notes.map(\.id) == [note]
        }
        #expect(model.state.alert == nil)
        await fixture.store.close()
    }

    @Test func undoRestore() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Old roadmap", body: "Ideas", createdAt: LibraryFixtures.now)
        try await store.store.trashNote(id: note, at: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)
        #expect(model.state.trash.map(\.id) == [note])

        model.restore([LibraryWindowState.rowID(.note, note)])
        try await waitUntil { undo.canUndo }
        #expect(undo.undoActionName == "Restore")
        #expect(try await store.store.trashRows().isEmpty)

        undo.undo()
        try await waitUntil { try await store.store.trashRows().map(\.id) == [note] }
        try await waitUntil { model.state.trash.map(\.id) == [note] }
    }

    @Test func folderWritesPromptForRecoveryButDeletionStaysAvailable() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Existing", body: "", createdAt: LibraryFixtures.now)
        try await store.store.createFolder(name: "Work", parentID: nil, at: LibraryFixtures.now)
        let folder = try #require(try await store.store.folders().first)
        let (model, undo) = await notesModel(store)
        let coordinator = try #require(model.notes)
        var prompts = 0
        coordinator.canWriteNotes = { false }
        coordinator.verifyRecovery = {
            prompts += 1
            return false
        }
        let actions = model.makeActions()
        actions.createFolder("New", nil)
        actions.renameFolder(folder.id, "Changed")
        actions.fileNotes([note], folder.id)
        try await waitUntil { prompts == 3 }
        #expect(try await store.store.folders() == [folder])
        #expect(try await store.store.libraryRows(.note).first?.folderID == nil)
        #expect(!undo.canUndo)

        actions.deleteFolder(folder.id)
        try await waitUntil { try await store.store.folders().isEmpty }
        #expect(prompts == 3)

        coordinator.verifyRecovery = { [weak coordinator] in
            prompts += 1
            coordinator?.canWriteNotes = { true }
            return true
        }
        actions.createFolder("Confirmed", nil)
        try await waitUntil { try await store.store.folders().first?.name == "Confirmed" }
        #expect(prompts == 4)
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
        var announcements: [String] = []
        let center = NoticeCenter(
            .init(announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        model.host.postOutcome = { center.post(NoticeCatalog.library($0)) }

        model.makeActions().tagNotes([erased, kept], "review")
        try await waitUntil { undo.canUndo }
        try await store.store.trashNote(id: erased, at: LibraryFixtures.now)
        try await store.store.deleteNoteNow(id: erased)

        undo.undo()
        try await waitUntil { !announcements.isEmpty }
        #expect(announcements == ["Nothing was undone This change can't be undone because a note in it was erased."])
        #expect(model.state.alert == nil)
        #expect(!undo.canRedo)
        #expect(try await store.store.tags().first?.noteCount == 1)
    }

    /// A refusal the sheet could not predict (here a tag added in the store since the snapshot loaded) is shown in
    /// a notice, never swallowed, and registers no Undo.
    @Test func aRefusedWriteShowsANotice() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        await store.store.setNoteIndexer(NoteIndexAdapter())
        let note = try await store.store.createNote(title: "Plan", body: "#project/halo", at: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)
        var announcements: [String] = []
        let center = NoticeCenter(
            .init(announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        model.host.postOutcome = { center.post(NoticeCatalog.library($0)) }
        try await store.store.commitNote(
            id: note, title: "Plan", body: "#project/halo #work/halo", author: .owner, at: LibraryFixtures.now)
        let tagPathsBefore = try await store.store.tags().map(\.path).sorted()
        let project = try #require(model.state.snapshot.tags.first { $0.path == "project/halo" }).id

        model.makeActions().renameTag(project, "work/halo")
        try await waitUntil { !announcements.isEmpty }
        #expect(announcements == ["This change wasn't made Another tag already has one of the new names."])
        #expect(model.state.alert == nil)
        #expect(try await store.store.tags().map(\.path).sorted() == tagPathsBefore)
        #expect(!undo.canUndo)
    }

    @Test func undoOfGroupedTrashRetainsRedoForSurvivingNote() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let purged = try await store.store.insertNote(title: "Private first", body: "", createdAt: LibraryFixtures.now)
        let surviving = try await store.store.insertNote(
            title: "Private second", body: "", createdAt: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        model.host.postOutcome = { outcomes.append($0) }
        model.moveToTrash([purged, surviving])
        try await waitUntil { undo.canUndo }
        try await store.store.deleteNoteNow(id: purged)
        undo.undo()
        try await waitUntil { !outcomes.isEmpty }
        #expect(outcomes == [.revertUnavailable(.undo, .erased, partial: true)])
        #expect(try await store.store.libraryRows(.note).map(\.id) == [surviving])
        #expect(undo.canRedo)
        undo.redo()
        try await waitUntil { try await store.store.trashRows().map(\.id) == [surviving] }
        #expect(outcomes.count == 1)
    }

    @Test func redoOfPurgedNoteReportsRedoAndLeavesNoUndo() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let note = try await store.store.insertNote(title: "Private", body: "", createdAt: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        model.host.postOutcome = { outcomes.append($0) }
        model.moveToTrash([note])
        try await waitUntil { undo.canUndo }
        undo.undo()
        try await waitUntil { try await store.store.trashRows().isEmpty }
        try await store.store.deleteNoteNow(id: note)
        undo.redo()
        try await waitUntil { !outcomes.isEmpty }
        #expect(outcomes == [.revertUnavailable(.redo, .erased, partial: false)])
        #expect(outcomes.map(NoticeCatalog.library).first?.title == "Nothing was redone")
        #expect(!undo.canUndo)
    }

    @Test func undoKeepsALaterMoveAndRedoesOnlyTheRevertedMove() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        for name in ["Work", "Archive"] {
            try await store.store.createFolder(name: name, parentID: nil, at: LibraryFixtures.now)
        }
        let folders = try await store.store.folders()
        let work = try #require(folders.first { $0.name == "Work" }).id
        let archive = try #require(folders.first { $0.name == "Archive" }).id
        let first = try await store.store.insertNote(title: "First", body: "", createdAt: LibraryFixtures.now)
        let second = try await store.store.insertNote(title: "Second", body: "", createdAt: LibraryFixtures.now)
        let (model, undo) = await notesModel(store)
        var announcements: [String] = []
        let center = NoticeCenter(
            .init(announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        model.host.postOutcome = { center.post(NoticeCatalog.library($0)) }
        model.makeActions().fileNotes([first, second], work)
        try await waitUntil { undo.canUndo }
        try await store.store.fileNotes(ids: [first], folderID: archive, at: Date())
        undo.undo()
        try await waitUntil { !announcements.isEmpty }
        #expect(
            announcements == [
                "Part of this change was kept It changed again afterward, so Undo left the newer version."
            ])
        try await waitUntil { model.state.snapshot.notes.first { $0.id == first }?.folderID == archive }
        #expect(model.state.snapshot.notes.first { $0.id == second }?.folderID == nil)
        #expect(undo.canRedo)
        undo.redo()
        try await waitUntil { model.state.snapshot.notes.first { $0.id == second }?.folderID == work }
        #expect(model.state.snapshot.notes.first { $0.id == first }?.folderID == archive)
        #expect(announcements.count == 1)
    }

    // MARK: Load states (D20)

    @Test func reopeningLibraryClearsTheLockedToast() async throws {
        let store = try await LibraryTestStore(keys: FailingOnceKeyStore(), open: false)
        defer { store.remove() }
        let rig = NotchRig()
        let toast = NoticeCenterTests.FakeToast()
        rig.notices.toast = toast
        let app = AppDelegate(
            networkDefaults: LibraryTestStore.defaults(), localStore: store.store, notices: rig.notices)
        let model = app.libraryModel

        await #expect(throws: (any Error).self) { try await store.store.open() }
        model.storeOpenFailed()
        rig.notices.storeOpened(false)
        try #require(toast.shown?.notice.row == .h5)

        await model.tryAgain()

        #expect(model.state.load == .ready)
        #expect(toast.shown == nil)
    }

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
        #expect(copy.sentence == "Your notes, meetings and dictations are still on this Mac.")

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
        try await waitUntil(timeout: waitLimit(.milliseconds(500))) { model.state.arrivals.isEmpty }

        let long = try await store.store.insertDictation(
            rawText: "A long hands-free dictation.", cleanedText: nil, bundleID: nil,
            createdAt: Date().addingTimeInterval(-300))
        await model.reload()
        #expect(model.state.arrivals == [long])
        try await waitUntil(timeout: waitLimit(.milliseconds(500))) { model.state.arrivals.isEmpty }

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

    /// QA RES-3: a failed open on a nearly full disk says so; a successful Try Again clears it.
    @Test func outOfSpaceIsNamedAndClearedByTryAgain() async throws {
        let keys = FailingOnceKeyStore()
        let store = try await LibraryTestStore(keys: keys, open: false)
        defer { store.remove() }
        let model = LibraryWindowModel(store: store.store, defaults: LibraryTestStore.defaults())
        _ = try? await store.store.open()
        model.storeOpenFailed(outOfSpace: true)
        guard case .unavailable(let copy) = model.state.body(elapsed: .infinity) else {
            Issue.record("expected the unavailable state, got \(model.state.body(elapsed: .infinity))")
            return
        }
        #expect(copy.title == "Your Mac is out of space")
        #expect(
            copy.sentence
                == "Your notes, meetings and dictations are still on this Mac. Free up some space, then try again.")
        #expect(copy.action == .tryAgain)

        await model.tryAgain()
        #expect(model.state.load == .ready)
        #expect(!model.state.outOfSpace)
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
    /// The window model over `store` with the notes coordinator the App attaches once the library opens, so the
    /// tag actions run as indexed body edits (add-notes-editor D13).
    private func notesModel(_ store: LibraryTestStore) async -> (LibraryWindowModel, UndoManager) {
        await store.store.setNoteIndexer(NoteIndexAdapter())
        let defaults = LibraryTestStore.defaults()
        let model = LibraryWindowModel(store: store.store, registry: LibraryFixtures.registry, defaults: defaults)
        let undo = UndoManager()
        model.undoManager = { undo }
        let settings = NotesSettings(defaults: defaults, history: DictationHistorySettings(defaults: defaults))
        let coordinator = NotesCoordinator(store: store.store, settings: settings, gate: NotesWorkGate())
        coordinator.undoManager = { undo }
        coordinator.notesChanged = { [weak model] in Task { await model?.reload() } }
        model.attachNotes(
            NoteViewContext(
                coordinator: coordinator, readingStyle: ReadingStyle(defaults: defaults),
                paste: NotePasteSupport(
                    settings: settings, attachments: NoteAttachments(store: store.store) { _ in nil }),
                links: .inert))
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
    func installRecoveredKeys(database: Data, audio: Data) async throws {
        try await inner.installRecoveredKeys(database: database, audio: audio)
    }
    func saveRecoverySecret(_ data: Data) async throws { await inner.saveRecoverySecret(data) }
    func retireRecoverySecret(matching secret: Data) async { await inner.retireRecoverySecret(matching: secret) }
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

    nonisolated var search: Halo.LibrarySearch {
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
    timeout: Duration = waitLimit(.seconds(5)), sourceLocation: SourceLocation = #_sourceLocation,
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
