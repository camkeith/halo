import AppKit
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPopoverCoordinatorTests {
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func aLibrarySheetClosesTheOpenCalendarEvent() async throws {
        let harness = CalendarSectionHarness(events: [CalendarModelHarness.event("review", day: 9, hour: 10)])
        harness.model.setAccessibility(reduceMotion: true)
        let section = harness.section
        let library = LibraryWindowModel(store: nil, defaults: harness.defaults)
        let controller = MainWindowController(model: library, calendar: section)
        let window = controller.window
        defer { window.close() }
        // Above other apps' windows, which would hide the calendar from its reads (see `showUnoccluded`).
        window.level = .floating
        library.state.select(.section(.calendar))
        try await PickerRig.activate(window)
        try #require(await harness.model.drawn(["review"]))

        let root = try #require(window.contentView)
        let anchor = NSView(frame: NSRect(x: 180, y: 130, width: 120, height: 40))
        root.addSubview(anchor)
        let key = CalendarModelHarness.key("review")
        let event = try #require(section.model.occurrences[key])
        section.model.selection = .event(key)
        section.popovers.openWeekEvent(event, in: section.model, calendar: section.calendar, at: anchor)
        try #require(section.model.openPopover == .event(key))
        let visibleChild = window.childWindows?.first { $0.isVisible }
        let child = try #require(visibleChild)

        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 250, height: 160), styleMask: [.titled], backing: .buffered,
            defer: false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet, completionHandler: nil)
        defer {
            if window.attachedSheet === sheet { window.endSheet(sheet) }
            sheet.orderOut(nil)
        }
        try #require(await eventually { window.attachedSheet === sheet })
        #expect(!child.isVisible)
        #expect(section.model.openPopover == nil)
        #expect(section.model.selection == .event(key))
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func weekEventAndGoToDateCloseBeforeReplacingEachOther() async throws {
        let harness = CalendarModelHarness(events: [
            CalendarModelHarness.event("review", title: "Review", day: 9, hour: 10)
        ])
        let model = harness.model
        harness.setAccessibility(reduceMotion: true)
        try #require(await harness.drawn(["review"]))
        let picker = PickerPresenter()
        let provider = SystemCalendarDatePickerProvider(presenter: picker)
        let defaults = try #require(UserDefaults(suiteName: "CalendarPopoverCoordinatorTests.\(UUID())"))
        let section = CalendarSection(
            model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)), router: CalendarFixtureRouter(),
            datePicker: provider)
        let key = CalendarModelHarness.key("review")
        let event = try #require(model.occurrences[key])
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 320, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let root = try #require(window.contentView)
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        root.addSubview(anchor)
        window.orderFront(nil)
        defer {
            picker.beforeClose = nil
            provider.closeGoToDate()
            section.popovers.dismissEvent(at: anchor)
            window.close()
        }
        try #require(await eventually { window.isVisible })

        let target = CalendarObjectKey.event(key)
        func openFromWeek() {
            model.selection = target
            section.popovers.openWeekEvent(event, in: model, calendar: section.calendar, at: anchor)
        }
        openFromWeek()
        try #require(model.openPopover == target)
        let original = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let originalOrigin = original.frame.origin
        picker.beforeShow = {
            #expect(!original.isVisible, "The event must be closed before Go to Date is presented.")
        }
        section.toggleGoToDate(below: root)
        try #require(provider.isGoToDateShown)
        try #require(!original.isVisible)
        #expect(model.openPopover == nil)

        picker.beforeClose = {
            #expect(window.childWindows?.contains(where: { $0.isVisible }) != true)
            #expect(model.openPopover == nil)
        }
        openFromWeek()
        try #require(model.openPopover == target)
        #expect(!provider.isGoToDateShown)
        #expect(picker.closes == 1)
        #expect(picker.closedImmediately)
        let reopened = try #require(window.childWindows?.first(where: { $0.isVisible }))
        #expect(reopened.frame.origin == originalOrigin, "Reopening uses the original Week block anchor.")
    }

    @Test func hiddenListAndOtherCalendarPopoversReplaceEachOther() async throws {
        let source = CalendarFixtureSource(kind: .dictation, items: [])
        let harness = CalendarSectionHarness(
            events: [CalendarModelHarness.event("review", title: "Review", day: 9, hour: 10)], haloSources: [source]
        ) { $0.haloKinds.remove(.dictation) }
        let section = harness.section
        let model = section.model
        harness.model.setAccessibility(reduceMotion: true)
        try #require(await harness.model.drawn(["review"]))

        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 920, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CalendarSectionHeader(section: section))
        window.contentView = host
        let eventAnchor = NSView(frame: NSRect(x: 100, y: 120, width: 100, height: 40))
        host.addSubview(eventAnchor)
        window.orderFront(nil)
        defer {
            section.dismissHiddenList()
            section.popovers.dismissGridPopovers()
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        try #require(await eventually { window.isVisible && section.activatePeriodTitle != nil })

        func children() -> [NSWindow] { window.childWindows?.filter(\.isVisible) ?? [] }
        section.showHiddenList()
        try #require(await eventually { children().count == 1 })
        let hidden = try #require(children().first)
        section.activatePeriodTitle?()
        try #require(section.datePicker.isGoToDateShown)
        #expect(!hidden.isVisible, "Go to Date must not overlap the hidden list while it closes.")
        // The transient picker can be shown without appearing in childWindows on a non-key test window.
        #expect(children().count <= 1)

        let key = CalendarModelHarness.key("review")
        let event = try #require(model.occurrences[key])
        model.selection = .event(key)
        section.popovers.openWeekEvent(event, in: model, calendar: section.calendar, at: eventAnchor)
        try #require(model.openPopover == .event(key))
        #expect(!section.datePicker.isGoToDateShown)
        try #require(children().count == 1)
        let weekWidth = try #require(children().first?.contentView?.frame.width)

        section.showHiddenList()
        try #require(await eventually { children().count == 1 && section.hiddenListRows != nil })
        #expect(model.openPopover == nil)
        let hiddenWidth = try #require(children().first?.contentView?.frame.width)
        #expect(hiddenWidth < weekWidth, "The shared native window must now contain the narrower hidden list.")

        // A timed Week block opens through the coordinator, not through a header action that clears the list.
        section.popovers.openWeekEvent(event, in: model, calendar: section.calendar, at: eventAnchor)
        try #require(model.openPopover == .event(key))
        #expect(section.hiddenListRows == nil)
        #expect(children().count == 1)
        #expect(children().first?.contentView?.frame.width == weekWidth)
    }

    private final class PickerPresenter: CalendarGoToDatePresenting {
        private(set) var isShown = false
        private(set) var closes = 0
        private(set) var closedImmediately = false
        var beforeShow: (() -> Void)?
        var beforeClose: (() -> Void)?

        func show(_ content: NSViewController, below anchor: NSView, onSystemClose: @escaping (NSEvent?) -> Void) {
            beforeShow?()
            isShown = true
        }

        func close(immediately: Bool) {
            beforeClose?()
            isShown = false
            closes += 1
            closedImmediately = immediately
        }
    }
}
