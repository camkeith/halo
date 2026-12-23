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
        let manager = UndoManager()
        manager.groupsByEvent = false
        let editor = MeetingSummaryEditor(store: store, undoManager: { manager })
        try await addDueItem(to: store, editor: editor)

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
        #expect(await eventuallyAsync { (try? await status()) == .done })
        manager.undo()
        #expect(await eventuallyAsync { (try? await status()) == .open })
    }

    /// The App draws the library before it opens meetings, so the store reaches Home's Overview after its first
    /// draw. Due comes then, whether or not the library changes again.
    @Test(arguments: [false, true]) func dueArrivesWhenMeetingsOpenAfterHomeWasDrawn(reloads: Bool) async throws {
        let temporary = try await TemporaryStore()
        defer { try? FileManager.default.removeItem(at: temporary.support) }
        let store = temporary.store
        try await addDueItem(to: store, editor: MeetingSummaryEditor(store: store, undoManager: { nil }))
        let library = LibraryWindowModel(store: store, defaults: LibraryTestStore.defaults())
        let calendar = CalendarSectionHarness().section
        let controller = MainWindowController(model: library, calendar: calendar)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        controller.show()
        await library.storeOpened()
        try await wait("Home's Overview") { calendar.homeShown }
        try await withAccessibility {
            #expect(find(.checkBox, "Done, Send the budget", in: window) == nil)
            library.meetingPages = MeetingPageContext(
                store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .notDownloaded },
                downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {})
            if reloads { await library.reload() }
            try await wait("the due row") { find(.checkBox, "Done, Send the budget", in: window) != nil }
        }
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

    /// Back returns to the place the Overview had, and so does a page SwiftUI built again.
    @Test(arguments: [false, true]) func theOverviewKeepsItsPlace(rebuilt: Bool) async throws {
        let temporary = try await TemporaryStore()
        defer { try? FileManager.default.removeItem(at: temporary.support) }
        let now = Calendar.current.startOfDay(for: .now).addingTimeInterval(15 * 3_600)
        let text = String(repeating: "Send Jon the renewal numbers before the board meets. ", count: 12)
        var ids: [String] = []
        for index in 0..<6 {
            ids.append(
                try await temporary.store.insertDictation(
                    rawText: "\(index) \(text)", cleanedText: nil, bundleID: nil,
                    createdAt: now.addingTimeInterval(-60 * Double(index + 1))))
        }
        let library = LibraryWindowModel(
            store: temporary.store, defaults: LibraryTestStore.defaults(), currentDate: { now })
        await library.storeOpened()
        // Four causes and five dictations are taller than the window at any width it can have.
        library.setAttention([.microphone, .typing, .hotkey, .listener])
        let controller = MainWindowController(model: library)
        let window = controller.window
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 860, height: 440))
        defer { window.close() }
        /// The Overview's own scroll view, once its page is taller than the window.
        func page() -> NSClipView? {
            guard library.state.path.isEmpty, library.state.showsHomeOverview, let content = window.contentView
            else { return nil }
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSScrollView }.first { scroll in
                !(scroll.documentView is NSTableView) && scroll.frame.width > 400
                    && (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height + 40
            }?.contentView
        }
        /// How far the page is scrolled from its top, which sits under the toolbar.
        func distance() -> CGFloat? {
            page().map { $0.bounds.minY + ($0.enclosingScrollView?.contentInsets.top ?? 0) }
        }
        func layout() -> String {
            allViews(in: window.contentView!).compactMap { $0 as? NSScrollView }
                .map { "\($0.frame) inset \($0.contentInsets.top) page \($0.documentView?.frame.height ?? 0)" }
                .joined(separator: "; ")
        }
        // The first layouts are narrow and have no toolbar yet, so the page is taller and starts higher in them.
        var inset: CGFloat?
        var steady = 0
        let settled = await eventually {
            let next = page()?.enclosingScrollView?.contentInsets.top
            steady = next == inset ? steady + 1 : 0
            inset = next
            return next != nil && steady > 40
        }
        try #require(settled, "\(layout())")
        let clip = try #require(page())
        clip.scroll(to: NSPoint(x: 0, y: 37 - (inset ?? 0)))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        try await wait("the offset to be kept") { abs(library.homeOverviewScroll - 37) <= 1 }

        if rebuilt {
            library.state.setMode(.timeline)
            try await wait("the timeline") { collectionTable(in: window) != nil }
            library.state.setMode(.overview)
        } else {
            library.state.path = [.item(.dictation, ids[0])]
            // Let the push replace the page before it is popped.
            try await Task.sleep(for: .milliseconds(500))
            controller.perform(.back)
        }
        func isBack() -> Bool { distance().map { abs($0 - 37) <= 1 } ?? false }
        let returned = await eventually(isBack)
        // It stays there: a late layout must not move it.
        try await Task.sleep(for: .milliseconds(300))
        #expect(
            returned && isBack(),
            "at \(String(describing: distance())), kept \(library.homeOverviewScroll), path \(library.state.path); \(layout())"
        )
    }

    /// The due items arrive after a rebuilt page appears; until then it is too short to reach its place.
    @Test func aRebuiltPageWaitsForItsDueItemsBeforeItScrolls() async throws {
        let temporary = try await TemporaryStore()
        defer { try? FileManager.default.removeItem(at: temporary.support) }
        let store = temporary.store
        let meeting = try await store.finishedMeeting(at: Self.date, turns: [(.me, "I will send the budget")])
        let input = try #require(try await store.meetingSummaryInput(id: meeting))
        try await store.saveMeetingSummary(
            .init(
                template: "general", modelID: "m", milliseconds: 1, droppedLines: 0,
                lines: (1...5).map {
                    .init(kind: .action, text: "Send budget \($0)", segmentIDs: [input.segments[0].id])
                }),
            for: input, at: Self.date)
        let editor = MeetingSummaryEditor(store: store, undoManager: { nil })
        for line in try #require(try await store.meetingSummary(meetingID: meeting)).lines {
            await editor.apply(.add(ids: [line.id]))
            await editor.apply(.setDueDay(id: line.id, "2020-01-02"))
        }
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        func page() -> NSWindow {
            host(
                HomeOverviewRoot(library: library, store: store, editor: editor, calendar: nil, fix: { _ in }),
                height: 260)
        }
        func clip(_ window: NSWindow) -> NSClipView? {
            guard let content = window.contentView else { return nil }
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSScrollView }.first?.contentView
        }
        func room(_ window: NSWindow) -> CGFloat {
            clip(window).map { ($0.documentView?.frame.height ?? 0) - $0.bounds.height } ?? 0
        }
        let first = page()
        try await wait("the due rows") { room(first) > 200 }
        let scrolled = try #require(clip(first))
        let place = room(first) - 5
        scrolled.scroll(to: NSPoint(x: 0, y: place))
        scrolled.enclosingScrollView?.reflectScrolledClipView(scrolled)
        try await wait("the offset to be kept") { abs(library.homeOverviewScroll - place) <= 1 }
        first.close()

        let second = page()
        defer { second.close() }
        try await wait("the page at its place") { clip(second).map { abs($0.bounds.minY - place) <= 1 } ?? false }
    }

    /// A finished meeting with one action item, "Send the budget", due on 2020-01-02.
    private func addDueItem(to store: LocalStore, editor: MeetingSummaryEditor) async throws {
        let meeting = try await store.finishedMeeting(at: Self.date, turns: [(.me, "I will send the budget")])
        let input = try #require(try await store.meetingSummaryInput(id: meeting))
        try await store.saveMeetingSummary(
            .init(
                template: "general", modelID: "m", milliseconds: 1, droppedLines: 0,
                lines: [.init(kind: .action, text: "Send the budget", segmentIDs: [input.segments[0].id])]),
            for: input, at: Self.date)
        let line = try #require(try await store.meetingSummary(meetingID: meeting)?.lines.first { $0.kind == .action })
        await editor.apply(.add(ids: [line.id]))
        await editor.apply(.setDueDay(id: line.id, "2020-01-02"))
    }

    private func host(_ view: some View, height: CGFloat = 900) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -4_000, y: -4_000, width: 720, height: height), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        return window
    }

    private func wait(_ what: Comment, _ done: () -> Bool) async throws { try #require(await eventually(done), what) }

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
