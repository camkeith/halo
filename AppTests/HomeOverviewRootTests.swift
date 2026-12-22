import AppKit
import HaloCore
import HaloData
import HaloUI
import SwiftUI
import Synchronization
import Testing

@testable import Halo

/// Home's live Overview over a real store and the fake calendar (add-home-dashboard D4).
@Suite(.serialized) @MainActor struct HomeOverviewRootTests {
    private static let date = Date(timeIntervalSince1970: 1_780_000_000)

    /// The row's checkbox writes the line through the editor, so the window's Undo takes it back.
    @Test func tickingADueItemReachesTheStoreAndUndoTakesItBack() async throws {
        let temporary = try await TemporaryStore()
        defer { try? FileManager.default.removeItem(at: temporary.support) }
        let store = temporary.store
        let meeting = try await store.finishedMeeting(at: Self.date, turns: [(.me, "I will send the budget")])
        let input = try #require(try await store.meetingSummaryInput(id: meeting))
        try await store.saveMeetingSummary(
            .init(
                template: "general", modelID: "m", milliseconds: 1, droppedLines: 0,
                lines: [.init(kind: .action, text: "Send the budget", segmentIDs: [input.segments[0].id])]),
            for: input, at: Self.date)
        let manager = UndoManager()
        manager.groupsByEvent = false
        let editor = MeetingSummaryEditor(store: store, undoManager: { manager })
        let line = try #require(try await store.meetingSummary(meetingID: meeting)?.lines.first { $0.kind == .action })
        await editor.apply(.add(ids: [line.id]))
        await editor.apply(.setDueDay(id: line.id, "2020-01-02"))

        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let window = host(
            HomeOverviewRoot(library: library, store: store, editor: editor, calendar: nil, fix: { _ in }))
        defer { window.close() }
        try await withAccessibility {
            var checkbox: NSObject?
            try await wait("the due row") {
                checkbox = find(.checkBox, "Done, Send the budget", in: window)
                return checkbox != nil
            }
            _ = checkbox?.perform(NSSelectorFromString("accessibilityPerformPress"))
        }
        func status() async throws -> ActionItemStatus? { try await store.actionItems().first?.line.status }
        func settle(_ expected: ActionItemStatus) async throws {
            for _ in 0..<500 {
                if try await status() == expected { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("the status never became \(expected)")
        }
        try await settle(.done)
        manager.undo()
        try await settle(.open)
    }

    /// Showing Home loads the calendar as the Calendar section does, and never asks for access.
    @Test func theOverviewNeverAsksForCalendarAccess() async throws {
        let harness = CalendarSectionHarness()
        harness.model.database.setAuthorization(.notDetermined)
        harness.section.setWindowVisible(true)
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let window = host(
            HomeOverviewRoot(library: library, store: nil, editor: nil, calendar: harness.section, fix: { _ in }))
        defer { window.close() }
        try await wait("Home to make the calendar visible") { harness.section.model.service.isVisible }
        #expect(harness.model.backend.counters.withLock { $0.accessRequests } == 0)
    }

    private func host(_ view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -4_000, y: -4_000, width: 720, height: 900), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        return window
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<500 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }

    /// Sets AppKit's process-wide accessibility flags for `body` and restores them.
    private func withAccessibility(_ body: () async throws -> Void) async throws {
        let app = NSApplication.shared
        let enhanced = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(enhanced, with: NSNumber(value: true))
        defer {
            app.perform(enhanced, with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        try await body()
    }

    private func find(_ role: NSAccessibility.Role, _ label: String, in window: NSWindow) -> NSObject? {
        func search(_ element: NSObject, depth: Int) -> NSObject? {
            func attribute(_ name: String) -> Any? {
                let selector = NSSelectorFromString(name)
                return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
            }
            if attribute("accessibilityRole") as? String == role.rawValue,
                attribute("accessibilityLabel") as? String == label
            {
                return element
            }
            guard depth < 40 else { return nil }
            for case let child as NSObject in attribute("accessibilityChildren") as? [Any] ?? [] {
                if let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        window.contentView?.layoutSubtreeIfNeeded()
        return window.contentView.flatMap { search($0, depth: 0) }
    }
}
