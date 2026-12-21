import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// GFM tables in the Reading view (design D5, K3): a view provider hosting a SwiftUI `Grid`,
/// each cell one accessibility element named by its column and row headers.
@Suite @MainActor struct ReadingTableTests {
    static let text = """
        | Task | Owner | Due |
        |:-----|:-----:|----:|
        | Draft | [[Cameron]] | 2026-12-10 |
        | Review | Sam | 2026-12-11 |
        | Ship | Lee | 2026-12-12 |
        """

    private func table(_ plan: ReadingPlan) throws -> ReadingTable {
        let kinds = plan.attachments.map(\.kind)
        guard case .table(let table) = try #require(kinds.first) else {
            Issue.record("no table")
            return ReadingTable(header: [], rows: [], alignments: [])
        }
        return table
    }

    @Test func twelveCellsWithHeaderLabels() throws {
        let table = try table(ReadingRenderer.plan(ReadingSource(text: Self.text)))
        #expect(table.columnCount == 3)
        #expect(table.header.count + table.rows.flatMap { $0 }.count == 12)
        #expect((0..<3).map { table.headerAccessibilityLabel(column: $0) } == ["Task", "Owner", "Due"])
        var labels: [String] = []
        for row in table.rows.indices {
            for column in 0..<3 { labels.append(table.accessibilityLabel(row: row, column: column)) }
        }
        #expect(labels.count == 9)
        #expect(labels[0] == "Task: Draft")
        #expect(labels[1] == "Owner, Draft: Cameron")
        #expect(labels[5] == "Due, Review: 2026-12-11")
        #expect(labels.allSatisfy { !$0.isEmpty })
    }

    @Test func alignmentComesFromTheDelimiterRow() throws {
        let table = try table(ReadingRenderer.plan(ReadingSource(text: Self.text)))
        #expect(table.alignments == [.leading, .center, .trailing])
    }

    @Test func aCellWithAWikilinkIsALink() throws {
        let table = try table(ReadingRenderer.plan(ReadingSource(text: Self.text)))
        let cell = table.rows[0][1]
        #expect(cell.text == "Cameron")
        #expect(
            cell.runs.contains { if case .link(.note(let link)) = $0.role { link.target == "Cameron" } else { false } })

        var opened: [String] = []
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "ReadingTableTests"))),
            actions: ReadingActions(openNote: { opened.append($0.target) }, toggleTask: { _ in }, links: .inert))
        let attributed = renderer.attributedCell(cell, header: false)
        let url = try #require(attributed.runs.compactMap(\.link).first)
        renderer.follow(url.absoluteString)
        #expect(opened == ["Cameron"])
    }

    /// `[[Roadmap\|the plan]]` in a row is a link to "Roadmap" showing "the plan" (task 1.14).
    @Test func aCellWithAnEscapedPipeWikilink() throws {
        let text = "| Name | Link |\n| --- | --- |\n| Plan | [[Roadmap\\|the plan]] |"
        let table = try table(ReadingRenderer.plan(ReadingSource(text: text)))
        let cell = table.rows[0][1]
        #expect(cell.text == "the plan")
        #expect(
            cell.runs.contains { if case .link(.note(let link)) = $0.role { link.target == "Roadmap" } else { false } })
    }

    @Test func hostViewStaysOnTextKit2() async throws {
        let plan = ReadingRenderer.plan(ReadingSource(text: "Before.\n\n" + Self.text + "\n\nAfter."))
        let harness = EditorHarness()
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: try #require(UserDefaults(suiteName: "ReadingTableTests"))),
            actions: .inert)
        renderer.render(plan, into: harness.textView)
        let view = harness.textView
        let layoutManager = try #require(view.textLayoutManager)
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        layoutManager.textViewportLayoutController.layoutViewport()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        #expect(view.textLayoutManager != nil)
        #expect(view.didSwitchToTextKit1 == false)
        let hosted = Self.descendants(of: view).compactMap { $0 as? HostedAttachmentView }
        #expect(hosted.count == 1)
        #expect((hosted.first?.frame.height ?? 0) > 60, "three rows and a header are laid out")
    }

    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
