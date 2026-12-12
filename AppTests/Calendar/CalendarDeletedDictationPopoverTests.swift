import AppKit
import HaloCore
import HaloData
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarDeletedDictationPopoverTests {
    @Test func deletingTheStoreRowKeepsThePositionedChildAfterAnchorUnregister() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        let child = fixture.popover.child
        let body = try #require(child.contentView)
        let positioning = try #require(fixture.popover.shownAnchor)
        #expect(positioning !== fixture.tick)
        #expect(positioning.superview === fixture.root)
        let frame = positioning.frame
        try await fixture.delete()
        fixture.unregisterTick()
        #expect(fixture.popover.isShown && fixture.model.openPopover == .halo(.dictation, fixture.id))
        #expect(fixture.popover.child === child && child.contentView === body)
        #expect(fixture.popover.shownAnchor === positioning && positioning.superview === fixture.root)
        #expect(positioning.frame == frame && fixture.popover.shows == 1)
        #expect(!fixture.window.isVisible && !child.isVisible)
    }

    @Test func deletionReplacesTheWordsAndActionsWithAFocusedClose() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        let child = fixture.popover.child
        let body = try #require(child.contentView)
        try #require(await eventually { fixture.button("Copy", in: body) != nil })
        let oldCopy = try #require(fixture.button("Copy", in: body))
        let oldOpen = try #require(fixture.button("Open in Dictations", in: body))
        let other = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        let otherText = NSTextView(frame: .zero)
        other.contentView = otherText
        try #require(other.makeFirstResponder(otherText))
        defer { other.close() }
        try await fixture.delete()
        try #require(await eventually { fixture.button("Copy", in: body) == nil })
        #expect(fixture.button("Open in Dictations", in: body) == nil)
        try #require(await eventually { fixture.labels(in: body).contains("This dictation was deleted.") })
        #expect(!fixture.labels(in: body).contains("Private shown words"))
        let close = try #require(fixture.button("Close", in: body))
        #expect(close.keyEquivalent == "\r")
        #expect(await eventually { child.firstResponder === close })
        #expect(other.firstResponder === otherText && !other.isKeyWindow)
        oldCopy.performClick(nil)
        oldOpen.performClick(nil)
        for _ in 0..<20 { await Task.yield() }
        #expect(fixture.router.performed.isEmpty)
        close.performClick(nil)
        #expect(await eventually { !fixture.popover.isShown && fixture.model.openPopover == nil })
    }

    enum Dismissal: CaseIterable { case target, period, search, hide, section, window, grid }

    @Test(arguments: Dismissal.allCases)
    func retainedDeletedChildStillClosesThroughEveryGridExit(route: Dismissal) async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        let positioning = try #require(fixture.popover.shownAnchor)
        try await fixture.delete()
        fixture.unregisterTick()
        try #require(fixture.popover.isShown)
        switch route {
        case .target: fixture.model.openPopover = nil
        case .period: fixture.section.showView(.month)
        case .search: fixture.section.beginSearch()
        case .hide: fixture.section.update { $0.haloKinds.remove(.dictation) }
        case .section: fixture.section.setVisible(false)
        case .window: fixture.section.setWindowVisible(false)
        case .grid: fixture.section.popovers.dismissGridPopovers()
        }
        #expect(await eventually { !fixture.popover.isShown && fixture.model.openPopover == nil })
        #expect(positioning.superview == nil)
    }

    @Test func anUnregisterOfALiveItemStillDismisses() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        fixture.unregisterTick()
        #expect(!fixture.popover.isShown && fixture.model.openPopover == nil)
    }

    @Test func aFailedSourceReadKeepsLiveContentRatherThanInventingDeletion() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        let body = try #require(fixture.popover.child.contentView)
        await fixture.store.store.close()
        await fixture.model.reloadHaloItems()
        #expect(fixture.model.haloItems.map(\.id) == [fixture.id])
        #expect(await eventually { fixture.button("Copy", in: body) != nil })
        #expect(!fixture.labels(in: body).contains("This dictation was deleted."))
    }

    @Test func localDictationCanOpenWhenEventKitAccessIsDenied() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        fixture.harness.database.setAuthorization(.denied)
        await fixture.model.service.checkAccess()
        try #require(fixture.model.service.access == .denied)
        try fixture.open()
        #expect(fixture.popover.isShown && fixture.model.openPopover == .halo(.dictation, fixture.id))
    }

    @Test func lastLiveGeometryFreezesAfterTheStoreRowIsDeleted() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        let positioning = try #require(fixture.popover.shownAnchor)
        let initial = positioning.frame
        fixture.tick.frame.origin.y += 40
        fixture.section.popovers.followDictation(fixture.id, in: fixture.model, at: fixture.tick)
        #expect(positioning.frame != initial)
        #expect(positioning.frame == fixture.tick.convert(fixture.tick.visibleRect, to: fixture.root))
        let lastLive = positioning.frame
        try await fixture.delete()
        fixture.tick.frame.origin.y += 80
        fixture.section.popovers.followDictation(fixture.id, in: fixture.model, at: fixture.tick)
        fixture.unregisterTick()
        #expect(fixture.popover.isShown && positioning.frame == lastLive)
        #expect(fixture.popover.shownAnchor === positioning && fixture.popover.shows == 2)
    }

    @Test func aFailedShowDoesNotLeaveAWindowOwnedPositionBehind() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        fixture.popover.acceptsShow = false
        let item = try #require(fixture.model.haloItems.first)
        fixture.section.popovers.openDictation(
            item, in: fixture.model, calendar: fixture.section.calendar, at: fixture.tick)
        #expect(!fixture.popover.isShown && fixture.model.openPopover == nil)
        #expect(fixture.root.subviews == [fixture.tick])
    }

    @Test func anOldDetailObserverCannotCloseItsReplacement() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        let oldBody = try #require(fixture.popover.child.contentView)
        let second = try await fixture.store.store.insertDictation(
            rawText: "Second words", cleanedText: nil, bundleID: nil, createdAt: FakeCalendar.date(9, 12))
        await fixture.model.reloadHaloItems()
        let item = try #require(fixture.model.haloItems.first { $0.id == second })
        let tick = NSView(frame: NSRect(x: 100, y: 300, width: 24, height: 28))
        fixture.root.addSubview(tick)
        fixture.model.openPopover = nil
        fixture.section.popovers.openDictation(
            item, in: fixture.model, calendar: fixture.section.calendar, at: tick)
        for _ in 0..<20 { await Task.yield() }
        #expect(fixture.popover.isShown && fixture.model.openPopover == .halo(.dictation, second))
        #expect(fixture.popover.child.contentView !== oldBody)
        #expect(fixture.popover.shows == 2)
    }

    @MainActor private final class Fixture {
        let store: LibraryTestStore
        let id: String
        let harness: CalendarModelHarness
        let section: CalendarSection
        let popover: OffscreenPopover
        let router: Router
        let window: NSWindow
        let root: NSView
        let tick: NSView
        let anchor = CalendarAnchor()
        var model: CalendarModel { harness.model }

        static func make() async throws -> Fixture {
            let store = try await LibraryTestStore()
            let id = try await store.store.insertDictation(
                rawText: "Private raw words", cleanedText: "Private shown words", bundleID: nil,
                createdAt: FakeCalendar.date(9, 10))
            let source = DictationCalendarSource(store: store.store, history: nil)
            let harness = CalendarModelHarness(haloSources: [source])
            try #require(await eventually { harness.model.haloItems.map(\.id) == [id] })
            return Fixture(store: store, id: id, harness: harness)
        }

        private init(store: LibraryTestStore, id: String, harness: CalendarModelHarness) {
            self.store = store
            self.id = id
            self.harness = harness
            popover = OffscreenPopover()
            router = Router()
            section = CalendarSection(
                model: harness.model, settingsStore: CalendarSettingsStore(defaults: LibraryTestStore.defaults()),
                clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)), router: router,
                datePicker: SystemCalendarDatePickerProvider(presenter: FakeGoToDatePresenter()), popover: popover)
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            root = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
            window.contentView = root
            tick = NSView(frame: NSRect(x: 100, y: 200, width: 24, height: 28))
            root.addSubview(tick)
            anchor.view = tick
            section.setVisible(true)
            section.setWindowVisible(true)
            section.popovers.registerDictationAnchor(anchor, for: id)
        }

        func open() throws {
            let item = try #require(model.haloItems.first { $0.id == id })
            model.selection = .halo(.dictation, id)
            section.popovers.openDictation(item, in: model, calendar: section.calendar, at: tick)
            try #require(popover.isShown)
        }

        func delete() async throws {
            try await store.store.deleteDictation(id: id)
            await model.reloadHaloItems()
            try #require(model.haloItems.isEmpty && model.openPopover == .halo(.dictation, id))
        }

        func unregisterTick() {
            section.popovers.unregisterDictationAnchor(anchor, for: id, in: model)
            tick.removeFromSuperview()
        }

        func close() {
            section.popovers.dismissGridPopovers()
            window.close()
            popover.child.close()
            store.remove()
        }

        func button(_ title: String, in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
        }

        func labels(in view: NSView) -> [String] {
            func walk(_ node: AnyObject) -> [String] {
                guard let accessible = node as? any NSAccessibilityProtocol else { return [] }
                let own = accessible.accessibilityLabel().map { [$0] } ?? []
                return own + (accessible.accessibilityChildren() ?? []).flatMap { walk($0 as AnyObject) }
            }
            view.layoutSubtreeIfNeeded()
            return walk(view)
        }
    }

    @MainActor private final class OffscreenPopover: NSPopover {
        private var presented = false
        var acceptsShow = true
        private(set) var shows = 0
        private(set) weak var shownAnchor: NSView?
        let child = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 360), styleMask: .borderless, backing: .buffered,
            defer: false)
        override var isShown: Bool { presented }

        override func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge) {
            guard acceptsShow else { return }
            child.isReleasedWhenClosed = false
            child.contentView = contentViewController?.view
            shownAnchor = positioningView
            shows += 1
            presented = true
        }

        override func close() {
            guard presented else { return }
            presented = false
            child.contentView = nil
            delegate?.popoverDidClose?(Notification(name: NSPopover.didCloseNotification, object: self))
        }
    }

    @MainActor private final class Router: CalendarLinkRouter {
        var performed: [CalendarAction] = []
        func availability(_ action: CalendarAction) -> CalendarActionAvailability { .shown(help: "Dictation action") }
        func isRecordIntentOn(_ key: OccurrenceKey) -> Bool { false }
        func perform(_ action: CalendarAction) async -> Bool {
            performed.append(action)
            return true
        }
    }
}
