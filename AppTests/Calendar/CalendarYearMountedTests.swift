import AppKit
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarYearMountedTests {
    @Test func yearTitleOpensItsDisplayedMonth() async throws {
        let harness = CalendarSectionHarness()
        let section = harness.section
        let june = FakeCalendar.date(1, month: 6)
        section.show(.year, containing: june)
        try await press("June", in: CalendarYearView(section: section))
        try #require(await eventually { section.model.period.view == .month })
        #expect(section.model.period.interval.start == june)
    }

    @Test(arguments: [CalendarViewKind.year, .month])
    func dayNamedJuneThirdOpensJuneThirdInTheDisplayZone(view: CalendarViewKind) async throws {
        let localDay = FakeCalendar.date(3, month: 6)
        let displayZone =
            TimeZone.current.secondsFromGMT(for: localDay) < 14 * 3600 ? "Pacific/Kiritimati" : "Etc/GMT+12"
        let harness = CalendarSectionHarness {
            $0.timeZoneSupport = true
            $0.displayZoneID = displayZone
        }
        let section = harness.section
        let day = try #require(section.calendar.date(from: DateComponents(year: 2026, month: 6, day: 3)))
        try #require(!Calendar.current.isDate(day, inSameDayAs: localDay))
        section.show(view, containing: day)
        if view == .year {
            try await press(localDay.formatted(.dateTime.month(.wide).day()), in: CalendarYearView(section: section))
        } else {
            try await press(
                localDay.formatted(.dateTime.weekday(.wide).month(.wide).day()), in: CalendarMonthView(section: section)
            )
        }
        try #require(await eventually { section.model.period.view == .day })
        #expect(section.model.period.interval.start == day)
    }

    private func press(_ label: String, in root: some View) async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 800), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: root.environment(\.accessibilityEnabled, true))
        window.contentView = host

        // SwiftUI's hit-tested elements implement AppKit's accessibility selectors without declaring
        // NSAccessibilityProtocol conformance. Look them up at native subview centers in this window.
        func buttons() -> [NSObject] {
            host.layoutSubtreeIfNeeded()
            var matches: [ObjectIdentifier: NSObject] = [:]
            func walk(_ view: NSView) {
                let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
                let point = window.convertPoint(toScreen: view.convert(center, to: nil))
                if let node = host.accessibilityHitTest(point) as? NSObject,
                    (node as AnyObject).accessibilityRole?() == .button,
                    (node as AnyObject).accessibilityLabel?() == label
                {
                    matches[ObjectIdentifier(node)] = node
                }
                for child in view.subviews { walk(child) }
            }
            walk(host)
            return Array(matches.values)
        }
        var target: NSObject?
        try #require(
            await eventually {
                let found = buttons()
                target = found.count == 1 ? found.first : nil
                return target != nil
            })
        let node = try #require(target)
        try #require((node as AnyObject).accessibilityPerformPress?() == true)
        #expect(!window.isVisible && !window.isKeyWindow)
    }
}
