import AppKit
import Testing

@testable import Halo
@testable import HaloUI

@MainActor @Suite(.serialized) struct LibraryBackScrollTests {
    enum Surface: CaseIterable {
        case dictationsTimeline, dictationsPointer, dictationsRapidReopen, dictationsList, dictationsSearch, homeSearch,
            homeSearchMenu
    }

    @Test(arguments: Surface.allCases)
    func backRestoresScrolledDictationRow(surface: Surface) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let now = Calendar.current.startOfDay(for: .now).addingTimeInterval(12 * 3_600)
        for index in 0..<48 {
            try await fixture.store.insertDictation(
                rawText: "Cobalt ledger row \(index)", cleanedText: nil, bundleID: nil,
                createdAt: now.addingTimeInterval(-Double(index)))
        }
        let dictations = await DictationsModelTests().makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        let library = LibraryWindowModel(store: fixture.store, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let fromHome = surface == .homeSearch || surface == .homeSearchMenu
        let origin = LibraryDestination.section(fromHome ? .home : .dictations)
        let searching = fromHome || surface == .dictationsSearch
        library.state.select(origin)
        let pointer = surface == .dictationsPointer || surface == .dictationsRapidReopen
        let ownerTimeline = surface == .dictationsTimeline || pointer
        library.state.setMode(ownerTimeline ? .timeline : .list)
        if searching { library.state.lens.query = "Cobalt" }

        let controller = MainWindowController(model: library, dictations: dictations)
        let window = controller.window
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 960, height: 440))
        defer { window.close() }

        func mountedTable() -> NSTableView? {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let table = collectionTable(in: window), table.numberOfRows >= 48 else { return nil }
            return table
        }
        try await waitUntil { mountedTable() != nil && (!searching || library.state.search?.query == "Cobalt") }
        let table = try #require(mountedTable())
        let scroll = try #require(table.enclosingScrollView)
        let clip = scroll.contentView
        // Leave a partial row at the top: restoring only the selected row would lose this offset.
        clip.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: 23).minY + 7))
        scroll.reflectScrolledClipView(clip)
        let row = 29
        func restorationPosition(in table: NSTableView, scroll: NSScrollView) -> CGFloat {
            let clip = scroll.contentView
            guard surface == .dictationsPointer else { return clip.bounds.minY }
            let visibleTop = table.convert(clip.bounds, from: clip).minY + scroll.contentInsets.top
            return table.rect(ofRow: row).minY - visibleTop
        }

        let previousSelection = dictations.selection
        try #require(window.makeFirstResponder(table))
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try await waitUntil {
            if ownerTimeline { return dictations.selection != previousSelection }
            return !library.state.selection.isEmpty
        }
        // Scrolling a SwiftUI list realizes its rows and refines their estimated heights.
        try await Task.sleep(for: .milliseconds(150))
        try #require(clip.bounds.minY > 0)
        var position = restorationPosition(in: table, scroll: scroll)
        if pointer {
            let expected = try #require(dictations.selection)
            table.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false)
            try await waitUntil { dictations.selection != expected }
            try await Task.sleep(for: .milliseconds(150))
            let rect = table.rect(ofRow: row)
            let aligned =
                clip.bounds.minY + rect.minY - table.convert(clip.bounds, from: clip).minY
                - scroll.contentInsets.top
            // The selected neighbor leaves 6.5 pt of the target under the toolbar. Native selection reveals it.
            clip.scroll(to: NSPoint(x: 0, y: aligned + 6.5))
            scroll.reflectScrolledClipView(clip)
            position = restorationPosition(in: table, scroll: scroll)
            if surface == .dictationsPointer {
                // A remounted table can refine earlier row heights while keeping the clicked row in place.
                try #require(abs(position + 6.5) <= 1)
            }
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let down = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let content = try #require(window.contentView)
            let probe = try #require(allViews(in: content).compactMap { $0 as? DictationViewportProbe.View }.first)
            // Exercise the native monitor callback directly so this regression can run in an offscreen window.
            probe.viewport?.observe(down)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            clip.scroll(to: NSPoint(x: 0, y: aligned))
            scroll.reflectScrolledClipView(clip)
            if surface == .dictationsRapidReopen {
                try await waitUntil { probe.selection == expected }
                try await checkRapidReopens(probe: probe, table: table, row: row, id: expected, aligned: aligned)
                return
            }
            let target = try #require(table.rowView(atRow: row, makeIfNecessary: true))
            let open = try #require(LedgerSelectionPainter.rowAction(in: target))
            open()
        } else if surface == .homeSearchMenu {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let rightClick = try #require(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try #require(table.menu(for: rightClick))
            let open = try #require(menu.item(withTitle: "Open"))
            #expect(menu.item(withTitle: "Copy") != nil)
            #expect(library.state.path.isEmpty)
            menu.performActionForItem(at: menu.index(of: open))
        } else {
            window.sendEvent(Key.returnKey.event(in: window))
        }
        try await waitUntil {
            guard case .item(.dictation, let id)? = library.state.path.last else { return false }
            return dictations.state.detail?.id == id && mountedTable() == nil
        }

        let openedID = try #require(dictations.state.detail?.id)
        controller.perform(.back)
        try await waitUntil { library.state.path.isEmpty && mountedTable() != nil }
        if surface == .dictationsPointer {
            let content = try #require(window.contentView)
            try await waitUntil {
                allViews(in: content).compactMap { $0 as? DictationViewportProbe.View }.contains { probe in
                    probe.viewport?.probe === probe && probe.selection == openedID
                }
            }
            // Let the restoration task sample the installed selection before the next navigation can cancel it.
            try await Task.sleep(for: .milliseconds(150))
        }
        try await waitUntil {
            guard let table = mountedTable(), let scroll = table.enclosingScrollView else { return false }
            return table.selectedRow == row && abs(restorationPosition(in: table, scroll: scroll) - position) <= 1
        }
        let restored = try #require(mountedTable())
        let restoredScroll = try #require(restored.enclosingScrollView)
        let restoredPosition = restorationPosition(in: restored, scroll: restoredScroll)
        #expect(library.state.destination == origin)
        #expect(library.state.lens.query == (searching ? "Cobalt" : ""))
        #expect(restored.selectedRow == row)
        #expect(abs(restoredPosition - position) <= 1)
        if surface == .dictationsPointer {
            #expect(abs(restoredPosition + 6.5) <= 1)
            let firstID = try #require(dictations.selection)
            let next = try #require(restored.rowView(atRow: row + 1, makeIfNecessary: true))
            let openNext = try #require(LedgerSelectionPainter.rowAction(in: next))
            openNext()
            try await waitUntil {
                guard case .item(.dictation, let id)? = library.state.path.last, id != firstID else { return false }
                return dictations.state.detail?.id == id && mountedTable() == nil
            }
        }
    }

    private func checkRapidReopens(
        probe: DictationViewportProbe.View, table: NSTableView, row: Int, id: String, aligned: CGFloat
    ) async throws {
        let viewport = try #require(probe.viewport)
        let window = try #require(table.window)
        let scroll = try #require(table.enclosingScrollView)
        let clip = scroll.contentView
        func reopen(at offset: CGFloat) throws {
            clip.scroll(to: NSPoint(x: 0, y: aligned + offset))
            scroll.reflectScrolledClipView(clip)
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let down = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            viewport.observe(down)
            viewport.open(id)
        }
        for cancelWithInput in [false, true] {
            try reopen(at: 6.5)
            let older = Task.immediate { await viewport.restoreOnReturn(showingTimeline: true) }
            try reopen(at: 10)
            clip.scroll(to: NSPoint(x: 0, y: aligned))
            scroll.reflectScrolledClipView(clip)
            // Keep the new restore waiting for its native selection until the old task has released its claim.
            probe.selection = nil
            let newer = Task.immediate { await viewport.restoreOnReturn(showingTimeline: true) }
            await older.value
            if cancelWithInput {
                let key = Key.returnKey.event(in: window)
                try #require(probe.table(at: key.locationInWindow) == nil)
                viewport.observe(key)
            }
            probe.selection = id
            await newer.value
            let expectedOffset = cancelWithInput ? aligned : aligned + 10
            #expect(
                abs(clip.bounds.minY - expectedOffset) <= 1, "same row reopened, input cancelled: \(cancelWithInput)")
        }
    }
}
