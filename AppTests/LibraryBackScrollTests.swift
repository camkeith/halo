import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct LibraryBackScrollTests {
    enum Surface: CaseIterable {
        case dictationsTimeline, dictationsList, dictationsSearch, homeSearch, homeSearchMenu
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
        library.state.setMode(surface == .dictationsTimeline ? .timeline : .list)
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
        let previousSelection = dictations.selection
        try #require(window.makeFirstResponder(table))
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try await waitUntil {
            if surface == .dictationsTimeline { return dictations.selection != previousSelection }
            return !library.state.selection.isEmpty
        }
        // Scrolling a SwiftUI list realizes its rows and refines their estimated heights.
        try await Task.sleep(for: .milliseconds(150))
        let offset = clip.bounds.minY
        try #require(offset > 0)
        if surface == .homeSearchMenu {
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

        controller.perform(.back)
        try await waitUntil { library.state.path.isEmpty && mountedTable() != nil }
        try await waitUntil {
            guard let table = mountedTable(), let clip = table.enclosingScrollView?.contentView else { return false }
            return table.selectedRow == row && abs(clip.bounds.minY - offset) <= 1
        }
        let restored = try #require(mountedTable())
        let restoredOffset = try #require(restored.enclosingScrollView?.contentView.bounds.minY)
        #expect(library.state.destination == origin)
        #expect(library.state.lens.query == (searching ? "Cobalt" : ""))
        #expect(restored.selectedRow == row)
        #expect(abs(restoredOffset - offset) <= 1)
    }
}
