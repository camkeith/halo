import AppKit
import HaloNotes
import SwiftUI
import Testing

@testable import HaloUI

/// The note inspector keeps its margins whichever tab shows. On macOS 27.0 the tab control asked for more than its column
/// once the tab changed, which moved everything in the inspector 15 pt toward the window's edges.
@Suite(.serialized) @MainActor struct NoteInspectorWidthTests {
    @Observable @MainActor final class Model {
        var tab = NoteInspectorTab.properties
        var state: NoteInspectorState

        init(_ state: NoteInspectorState) { self.state = state }
    }

    /// The inspector in a split view's column, as the note page shows it.
    private struct Page: View {
        @Bindable var model: Model

        var body: some View {
            NavigationSplitView {
                List { Text("Notes") }.navigationSplitViewColumnWidth(HaloTokens.Layout.sidebarIdeal)
            } detail: {
                NavigationStack {
                    ScrollView { Text("Q1 planning") }
                        .inspector(isPresented: .constant(true)) {
                            VStack(spacing: 0) {
                                NoteInspectorView(
                                    tab: $model.tab, state: model.state, actions: NoteInspectorActions(),
                                    mentionsExpanded: true)
                            }
                            .inspectorColumnWidth(
                                min: HaloTokens.Layout.inspectorMin, ideal: HaloTokens.Layout.inspectorIdeal,
                                max: HaloTokens.Layout.inspectorMax)
                        }
                }
            }
            .frame(minWidth: HaloTokens.Layout.mainWindowWidthMin, minHeight: HaloTokens.Layout.mainWindowHeightMin)
        }
    }

    @Test func everyTabKeepsTheMargins() throws {
        let line = LinkLine(
            text: "They want one click and a saved destination, which belongs in Q1 planning.", marked: [])
        let state = NoteInspectorState(
            properties: PropertiesPanelState.make(
                FrontMatterReader.read("---\ndue: next week\n---\n"), types: ["due": .date]),
            links: LinksPanelState(
                backlinks: [], outgoing: [], unresolved: [],
                mentions: (0..<12).map {
                    MentionHit(id: "m\($0)", noteID: "n", noteTitle: "Northwind call", line: line)
                }),
            outline: OutlineState.make(HaloMarkdown.parse("# One\n## Two\n"), caret: 0),
            history: HistoryPanelState(rows: [], noteTitle: "Q1 planning"))
        let model = Model(state)
        let window = NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingController(rootView: Page(model: model))
        hosting.sceneBridgingOptions = .all
        window.contentViewController = hosting
        window.setContentSize(
            NSSize(width: HaloTokens.Layout.mainWindowWidthIdeal, height: HaloTokens.Layout.mainWindowHeightIdeal))
        window.setFrameOrigin(NSPoint(x: -6_000, y: -6_000))
        window.orderFront(nil)
        let content = try #require(window.contentView)
        for tab in [NoteInspectorTab.properties, .links, .outline, .history, .properties] {
            model.tab = tab
            for _ in 0..<5 {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
                content.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            let views = descendants(content)
            let picker = try #require(views.compactMap { $0 as? NSSegmentedControl }.first)
            let frame = picker.convert(picker.bounds, to: nil)
            // The tab's own scroll view, which starts at the column's edge.
            let scrolls = views.compactMap { $0 as? NSScrollView }.map { $0.convert($0.bounds, to: nil) }
            let column = try #require(scrolls.max { $0.minX < $1.minX })
            let report = "\(tab): tabs \(frame), column \(column), tabs ask for \(picker.intrinsicContentSize.width)"
            #expect(abs(column.maxX - content.bounds.maxX) <= 1, "\(report)")
            #expect(abs(frame.minX - column.minX - HaloTokens.Spacing.lg) <= 1, "\(report)")
            #expect(abs(column.maxX - frame.maxX - HaloTokens.Spacing.lg) <= 1, "\(report)")
        }
    }

    private func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
}
