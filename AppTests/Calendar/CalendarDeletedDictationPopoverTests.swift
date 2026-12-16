import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing
import Vision

@testable import Halo
@testable import HaloData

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
        if let path = ProcessInfo.processInfo.environment["HALO_DELETED_POPOVER_SNAPSHOT"] {
            body.layoutSubtreeIfNeeded()
            let bitmap = try #require(body.bitmapImageRepForCachingDisplay(in: body.bounds))
            body.cacheDisplay(in: body.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(filePath: path))
        }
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

    @Test(arguments: [nil, 0, 59_999] as [Int?])
    func livePopoverDisplaysOnlyARecordedDuration(audioMilliseconds: Int?) async throws {
        let fixture = try await Fixture.make(audioMilliseconds: audioMilliseconds)
        defer { fixture.close() }
        try fixture.open()
        let body = try #require(fixture.popover.child.contentView)
        try #require(await eventually { fixture.button("Copy", in: body) != nil })
        body.layoutSubtreeIfNeeded()
        let bitmap = try #require(body.bitmapImageRepForCachingDisplay(in: body.bounds))
        body.cacheDisplay(in: body.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage)
        let opaque = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        opaque.setFillColor(CGColor(gray: 1, alpha: 1))
        opaque.fill(bounds)
        opaque.draw(image, in: bounds)
        let recognition = VNRecognizeTextRequest()
        let rendered = try #require(opaque.makeImage())
        let performed = Result { try VNImageRequestHandler(cgImage: rendered).perform([recognition]) }
        if recognition.results?.isEmpty ?? true, let reason = await calendarTextRecognitionUnavailable(rendered) {
            withKnownIssue(Comment(rawValue: reason)) {
                try performed.get()
                #expect(recognition.results?.isEmpty == false)
            }
            #expect(!fixture.window.isVisible && !fixture.popover.child.isVisible)
            return
        }
        try performed.get()
        let text = try #require(recognition.results?.compactMap { $0.topCandidates(1).first?.string })
            .joined(separator: " ")
        try #require(text.contains("Private shown words"))
        #expect(
            (text.range(of: #"(?<![0-9])0:00(?![0-9])"#, options: .regularExpression) != nil)
                == (audioMilliseconds == 0))
        #expect(
            (text.range(of: #"(?<![0-9])0:59(?![0-9])"#, options: .regularExpression) != nil)
                == (audioMilliseconds == 59_999))
        #expect(!fixture.window.isVisible && !fixture.popover.child.isVisible)
    }

    enum Dismissal: CaseIterable { case target, period, search, hide, section, window, grid, weekdays, zoneSupport }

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
        case .weekdays: fixture.section.update { $0.daysPerWeek = 5 }
        case .zoneSupport: fixture.section.update { $0.timeZoneSupport = true }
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
        #expect(
            positioning.frame
                == fixture.tick.convert(fixture.tick.bounds.intersection(fixture.tick.visibleRect), to: fixture.root))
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

    @Test func aFullyClippedLiveTickUsesTheNearestViewportEdgeThenFreezesOnDeletion() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        let clip = NSClipView(frame: NSRect(x: 0, y: 100, width: 640, height: 240))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 1000))
        fixture.root.addSubview(clip)
        clip.documentView = document
        fixture.tick.removeFromSuperview()
        document.addSubview(fixture.tick)
        try fixture.open()
        let positioning = try #require(fixture.popover.shownAnchor)
        clip.scroll(to: NSPoint(x: 0, y: 400))
        try #require(fixture.tick.bounds.intersection(fixture.tick.visibleRect).isEmpty)
        fixture.section.popovers.followWeekViewport(in: clip, model: fixture.model, calendar: fixture.section.calendar)
        let expected = PopoverPlacement(
            anchor: .gridItem(fixture.tick.convert(fixture.tick.bounds, to: fixture.root)),
            visibleRect: clip.convert(clip.visibleRect, to: fixture.root), leadingInset: TimeGutterView.width,
            topInset: 0, isFlipped: fixture.root.isFlipped,
            viewOnScreen: fixture.window.convertToScreen(fixture.root.convert(fixture.root.bounds, to: nil)),
            screens: NSScreen.screens.map(\.visibleFrame), popoverWidth: 320
        ).rect
        #expect(positioning.frame == expected && expected.height == PopoverPlacement.minimumStrip.height)
        try await fixture.delete()
        fixture.unregisterTick()
        #expect(fixture.popover.isShown && positioning.frame == expected)
    }

    @Test func joiningAClusterDismissesThroughTheStableAnchorWrapper() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        _ = try await fixture.store.store.insertDictation(
            rawText: "Grouped words", cleanedText: nil, bundleID: nil, createdAt: FakeCalendar.date(9, 10, 1))
        await fixture.model.reloadHaloItems()
        try #require(
            CalendarDictationCluster.items(at: fixture.id, in: fixture.model, calendar: fixture.section.calendar).count
                == 2)
        let passive = NSView(frame: fixture.tick.frame)
        fixture.root.addSubview(passive)
        fixture.anchor.view = passive
        fixture.section.popovers.dismissDictation(at: passive)
        #expect(!fixture.popover.isShown && fixture.model.openPopover == nil)
    }

    @Test func aLiveUnregisterClosesAfterTheWeakOriginalViewIsReleased() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        var original: NSView? = NSView(frame: fixture.tick.frame)
        // A box, not `weak var`: Xcode 27 rejects a weak variable that is never mutated, and Swift 6.2 has no `weak let`.
        let weakOriginal = WeakView(original)
        fixture.root.addSubview(try #require(original))
        fixture.anchor.view = original
        let item = try #require(fixture.model.haloItems.first)
        fixture.section.popovers.openDictation(
            item, in: fixture.model, calendar: fixture.section.calendar, at: try #require(original))
        original?.removeFromSuperview()
        original = nil
        let originalReleased = await eventually { weakOriginal.view == nil && fixture.anchor.view == nil }
        try #require(originalReleased)
        fixture.section.popovers.unregisterDictationAnchor(fixture.anchor, for: fixture.id, in: fixture.model)
        #expect(!fixture.popover.isShown && fixture.model.openPopover == nil)
    }

    @Test func anOldWrapperCannotDismissItsReplacementForTheSameID() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        try fixture.open()
        let replacement = CalendarAnchor()
        let tick = NSView(frame: NSRect(x: 100, y: 300, width: 24, height: 28))
        fixture.root.addSubview(tick)
        replacement.view = tick
        fixture.section.popovers.registerDictationAnchor(replacement, for: fixture.id)
        fixture.section.popovers.followDictation(fixture.id, in: fixture.model, at: tick)
        fixture.section.popovers.unregisterDictationAnchor(fixture.anchor, for: fixture.id, in: fixture.model)
        #expect(fixture.popover.isShown && fixture.model.openPopover == .halo(.dictation, fixture.id))
        fixture.section.popovers.unregisterDictationAnchor(replacement, for: fixture.id, in: fixture.model)
        #expect(!fixture.popover.isShown && fixture.model.openPopover == nil)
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

        static func make(audioMilliseconds: Int? = nil) async throws -> Fixture {
            let store = try await LibraryTestStore()
            let id = try await store.store.insertDictation(
                rawText: "Private raw words", cleanedText: "Private shown words", bundleID: nil,
                createdAt: FakeCalendar.date(9, 10))
            if let audioMilliseconds {
                try await store.store.withWrite { db in
                    try db.execute(
                        sql: "UPDATE dictation SET audio_ms = ? WHERE id = ?", arguments: [audioMilliseconds, id])
                }
            }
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

    }

    @MainActor private final class OffscreenPopover: NSPopover {
        private var presented = false
        var acceptsShow = true
        private(set) var shows = 0
        private(set) weak var shownAnchor: NSView?
        let child: NSWindow = {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 360), styleMask: .borderless, backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            return window
        }()
        override var isShown: Bool { presented }

        override func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge) {
            guard acceptsShow else { return }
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

/// Holds a view weakly, so a test can watch it be released.
private final class WeakView {
    weak var view: NSView?

    init(_ view: NSView?) {
        self.view = view
    }
}
