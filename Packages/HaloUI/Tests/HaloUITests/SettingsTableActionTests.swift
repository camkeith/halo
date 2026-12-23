import AppKit
import SwiftUI
import Testing

@testable import HaloUI

@MainActor @Suite(.serialized) struct SettingsTableActionTests {
    /// Over a scroll bar that always shows, the header ends in the table's corner view: `ground`, as the header is.
    @Test func theHeadersCornerIsGround() throws {
        let state = DictionarySettingsViewState(rows: [.init(id: "word", word: "Szaphir")])
        let window = host(DictionarySettingsView(state: state, actions: .init()))
        defer { window.close() }
        let table = try #require(descendants(of: window.contentView).compactMap { $0 as? NSTableView }.first)
        #expect(table.cornerView is LedgerTableCorner)
    }

    /// It paints its own few points only, never the rows beside it.
    @Test func theHeadersCornerStaysInsideItself() throws {
        final class Page: NSView {
            override func draw(_ dirtyRect: NSRect) {
                NSColor.white.setFill()
                bounds.fill()
            }
        }
        let page = Page(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        page.appearance = NSAppearance(named: .darkAqua)
        page.addSubview(LedgerTableCorner(frame: NSRect(x: 80, y: 80, width: 20, height: 20)))
        let rep = try #require(page.bitmapImageRepForCachingDisplay(in: page.bounds))
        page.cacheDisplay(in: page.bounds, to: rep)
        let scale = rep.pixelsWide / 100
        let rows = try #require(rep.colorAt(x: 40 * scale, y: 60 * scale)?.usingColorSpace(.sRGB))
        let corner = try #require(rep.colorAt(x: 90 * scale, y: 10 * scale)?.usingColorSpace(.sRGB))
        #expect(rows.brightnessComponent > 0.95 && corner.brightnessComponent < 0.2)
    }

    @Test func dictionaryHeadersAndSuggestionsHaveNoEditAction() async throws {
        let state = DictionarySettingsViewState(
            rows: [.init(id: "word", word: "Szaphir", learned: .init(date: .now, path: nil))],
            suggestions: [.init(id: "pair", wrong: "Cubectl", right: "kubectl")], filter: .learned)
        let window = host(DictionarySettingsView(state: state, actions: .init()))
        defer { window.close() }
        let table = try #require(descendants(of: window.contentView).compactMap { $0 as? NSTableView }.first)
        #expect(table.selectionHighlightStyle != .none)
        let editable = (0..<table.numberOfRows).filter { index in
            table.rowView(atRow: index, makeIfNecessary: true).flatMap(LedgerSelectionPainter.rowAction(in:)) != nil
        }
        #expect(table.numberOfRows == 4)
        #expect(editable == [3])
        let entry = try #require(table.rowView(atRow: 3, makeIfNecessary: true))
        let edit = try #require(LedgerSelectionPainter.rowAction(in: entry))
        edit()
        func editingWord() -> Bool {
            window.contentView?.layoutSubtreeIfNeeded()
            return descendants(of: window.contentView).compactMap { $0 as? NSTextField }
                .contains { $0.isEditable && $0.stringValue == "Szaphir" }
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while !editingWord(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(editingWord())
    }

    @Test func unsavedDictionaryDraftDisablesOtherRowActions() throws {
        let state = DictionarySettingsViewState(rows: [.init(id: "word", word: "Szaphir")])
        let window = host(
            DictionarySettingsView(state: state, actions: .init(), opening: .newRow(word: "Unsent", aliases: "")))
        defer { window.close() }
        let table = try #require(descendants(of: window.contentView).compactMap { $0 as? NSTableView }.first)
        #expect(table.numberOfRows == 2)
        for index in 0..<table.numberOfRows {
            let row = try #require(table.rowView(atRow: index, makeIfNecessary: true))
            #expect(LedgerSelectionPainter.rowAction(in: row) == nil)
        }
        #expect(
            descendants(of: window.contentView).compactMap { $0 as? NSTextField }.contains {
                $0.stringValue == "Unsent"
            })
    }

    @Test func snippetsActionUsesTheRenderedSortOrder() throws {
        let state = SnippetsSettingsViewState(rows: [
            .init(id: "less", trigger: "addr", expansion: "Address", uses: 1),
            .init(id: "more", trigger: "sig", expansion: "Signature", uses: 8),
        ])
        var opened: [String?] = []
        let actions = SnippetsSettingsActions(editor: { id in
            opened.append(id)
            return SnippetEditorState(id: id, triggerKey: { $0 }, preview: { $0 })
        })
        let window = host(SnippetsSettingsView(state: state, actions: actions))
        defer { window.close() }
        let table = try #require(descendants(of: window.contentView).compactMap { $0 as? NSTableView }.first)
        #expect(table.selectionHighlightStyle != .none)
        let first = try #require(table.rowView(atRow: 0, makeIfNecessary: true))
        let edit = try #require(LedgerSelectionPainter.rowAction(in: first))
        edit()
        #expect(opened == ["more"])
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func hoverEntersAndLeavesTheRenderedRow(appearance: NSAppearance.Name) async throws {
        let state = SnippetsSettingsViewState(rows: [.init(id: "sig", trigger: "sig", expansion: "Signature")])
        let window = host(SnippetsSettingsView(state: state, actions: .init()))
        defer { window.close() }
        window.appearance = NSAppearance(named: appearance)
        let table = try #require(descendants(of: window.contentView).compactMap { $0 as? NSTableView }.first)
        let row = try #require(table.rowView(atRow: 0, makeIfNecessary: true))
        let owner = try #require(table.trackingAreas.compactMap { $0.owner as? LedgerSelectionPainter }.first)
        try #require(owner.responds(to: #selector(NSResponder.mouseEntered(with:))))
        try #require(owner.responds(to: #selector(NSResponder.mouseMoved(with:))))
        try #require(owner.responds(to: #selector(NSResponder.mouseExited(with:))))
        func deliver(_ selector: Selector, _ type: NSEvent.EventType) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let bounds = table.rect(ofRow: 0)
            let point = table.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            let event = try #require(
                NSEvent.enterExitEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
            _ = owner.perform(selector, with: event)
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while row.layer?.sublayers?.contains(where: { $0.name == LedgerSelectionPainter.layerName && !$0.isHidden })
            != true,
            ContinuousClock.now < deadline
        {
            try deliver(#selector(NSResponder.mouseEntered(with:)), .mouseEntered)
            try await Task.sleep(for: .milliseconds(20))
        }
        let fill = try #require(row.layer?.sublayers?.first { $0.name == LedgerSelectionPainter.layerName })
        #expect(!fill.isHidden)
        try deliver(#selector(NSResponder.mouseExited(with:)), .mouseExited)
        while !fill.isHidden, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fill.isHidden)
        #expect(table.selectedRowIndexes.isEmpty)
    }

    // Receive the table's active-in-key-window tracking callbacks without ordering a test window onscreen.
    private final class TestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private func host(_ content: some View) -> NSWindow {
        let window = TestWindow(contentViewController: NSHostingController(rootView: content))
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 940, height: 620))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func descendants(of view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { descendants(of: $0) }
    }
}
