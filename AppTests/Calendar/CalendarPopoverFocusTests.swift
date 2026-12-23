import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// How the list popovers draw (add-calendar-views D12, D16). Keyboard focus is the selected row's `graphite` outline, and
/// one around an event opened from the list only while Keyboard navigation is on: the system's frame around either cut
/// through their text. Fake data only.
@MainActor
@Suite(.serialized, .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
struct CalendarPopoverFocusTests {
    @Test(arguments: [false, true])
    func theOverflowListOutlinesItsRowAndAnOpenedEventItsContent(keyboardNavigation: Bool) async throws {
        let ids = ["first", "second", "third"]
        let harness = CalendarModelHarness(
            events: ids.enumerated().map { index, id in
                CalendarModelHarness.event(id, title: "Review \(index)", day: 9, hour: 2 + index)
            })
        try #require(await harness.drawn(Set(ids)))
        harness.setAccessibility(reduceMotion: true)
        let popovers = CalendarPopoverCoordinator(
            router: CalendarFixtureRouter(), keyboardNavigation: { keyboardNavigation })
        let (window, anchor) = try makeAnchor()
        defer {
            popovers.dismissGridPopovers()
            window.close()
        }
        popovers.openClusterOverflow(
            day: FakeCalendar.date(9), keys: ids.map(CalendarModelHarness.key), span: "2 to 5 AM", model: harness.model,
            calendar: .current, at: anchor, openDay: {})
        let child = try popover(of: window)
        try await expectRowOutline(in: child)

        // Return opens the first event in the same popover, indented once, like any event popover.
        try press("\r", keyCode: 36, in: child)
        try #require(await eventually { harness.model.openPopover == .event(CalendarModelHarness.key("first")) })
        let content = try #require(child.contentView)
        func trailingGap() -> CGFloat? {
            CalendarPopoverController.buttons(in: content).first { $0.title == "Close" }
                .map { content.bounds.maxX - $0.convert($0.bounds, to: content).maxX }
        }
        try #require(await eventually { trailingGap() != nil })
        #expect(await eventually { (trailingGap() ?? .infinity) < HaloTokens.Spacing.xl2 }, "\(trailingGap() ?? -1)")
        func outlined(_ picture: Picture) -> Bool { picture.run(x: Self.rootOutline) > 40 }
        guard let picture = try await picture(of: child, until: { outlined($0) || !keyboardNavigation }) else { return }
        #expect(outlined(picture) == keyboardNavigation)
        #expect(
            CalendarPopoverController.buttons(in: content).allSatisfy { $0.focusRingType != .none },
            "The buttons keep their focus rings.")
        expectNoSystemFrame(picture)
    }

    @Test func theDictationListOutlinesItsRow() async throws {
        let items = [2, 5, 11].map { minute in
            CalendarHaloItem(
                id: "dictation-\(minute)", kind: .dictation, start: FakeCalendar.date(9, 9, minute),
                end: FakeCalendar.date(9, 9, minute), title: "Note \(minute)")
        }
        let harness = CalendarModelHarness(haloSources: [CalendarFixtureSource(kind: .dictation, items: items)])
        try #require(await eventually { harness.model.haloItems.count == items.count })
        harness.setAccessibility(reduceMotion: true)
        let popovers = CalendarPopoverCoordinator(router: CalendarFixtureRouter(), keyboardNavigation: { false })
        let (window, anchor) = try makeAnchor()
        defer {
            popovers.dismissGridPopovers()
            window.close()
        }
        popovers.openDictation(items[0], in: harness.model, calendar: .current, at: anchor)
        try await expectRowOutline(in: popover(of: window))
    }

    /// "2 AM" is shorter than "3:10 AM", and its title started further to the left.
    @Test func theTitlesOfTheOverflowListLineUp() async throws {
        let starts = [
            "first": FakeCalendar.date(9, 2), "second": FakeCalendar.date(9, 3, 10), "third": FakeCalendar.date(9, 4),
        ]
        let harness = CalendarModelHarness(
            events: starts.map { FakeCalendar.event(FakeCalendar.fields($0, title: "Review", start: $1)) })
        try #require(await harness.drawn(Set(starts.keys)))
        harness.setAccessibility(reduceMotion: true)
        let popovers = CalendarPopoverCoordinator(router: CalendarFixtureRouter(), keyboardNavigation: { false })
        let (window, anchor) = try makeAnchor()
        defer {
            popovers.dismissGridPopovers()
            window.close()
        }
        popovers.openClusterOverflow(
            day: FakeCalendar.date(9), keys: starts.keys.map(CalendarModelHarness.key), span: "2 to 5 AM",
            model: harness.model, calendar: .current, at: anchor, openDay: {})
        let child = try popover(of: window)
        let times = starts.values.map { CalendarTimeText.time($0, calendar: .current) }
        // The margin, the row's own, the color square, then the time, each with the space after it.
        let title =
            HaloTokens.Spacing.lg + HaloTokens.Spacing.xs + 10 + HaloTokens.Spacing.sm
            + CalendarListTime.width(of: times) + HaloTokens.Spacing.sm
        // The upright of the "R" in each row's "Review", below the heading.
        func uprights(_ picture: Picture) -> Int {
            let edge = picture.size.width - HaloTokens.Spacing.lg - 1
            guard let list = picture.runs(x: [edge]).first(where: { $0.count >= 14 })?.lowerBound else { return 0 }
            return picture.runs(x: [title + 0.5, title + 1, title + 1.5, title + 2, title + 2.5])
                .filter { $0.lowerBound > list - 4 && $0.count >= 6 }.count
        }
        guard let picture = try await picture(of: child, until: { uprights($0) == starts.count }) else { return }
        #expect(uprights(picture) == starts.count)
    }

    // MARK: Checks

    /// Inside the popover's edge, where the opened event's outline runs.
    private static let rootOutline: CGFloat = 5

    /// The selected row has its outline, 1 pt inside its trailing edge, and nothing is drawn around the list.
    private func expectRowOutline(in child: NSWindow) async throws {
        let width = try #require(child.contentView).bounds.width
        let edge = width - HaloTokens.Spacing.lg - 1
        guard let picture = try await picture(of: child, until: { $0.run(x: edge) >= 12 }) else { return }
        #expect(picture.run(x: edge) >= 12, "The selected row has no outline.")
        #expect(picture.run(x: edge) < 32, "One row is outlined, not the list.")
        // The heading is ink, as an event's title is, not the popover's grey.
        let list = try #require(picture.runs(x: [edge]).first { $0.count >= 14 }?.lowerBound)
        #expect(picture.darkest(rows: 16..<(list - 8)) < 48)
        expectNoSystemFrame(picture)
    }

    /// The system draws its frame up to 4 pt outside the focused view, so in the popover's side margins. The opened
    /// event's own outline only crosses them, 2 pt thick, at its top and bottom.
    private func expectNoSystemFrame(_ picture: Picture) {
        for offset in [1.5, 2.5] as [CGFloat] {
            for x in [HaloTokens.Spacing.lg - offset, picture.size.width - HaloTokens.Spacing.lg + offset] {
                #expect(picture.run(x: x, contrast: 24) <= 4, "A line is drawn beside the content, at \(x).")
            }
        }
    }

    // MARK: Pictures

    /// The popover's content as drawn, in points from its top leading corner.
    private struct Picture {
        let bitmap: NSBitmapImageRep
        let origin: CGPoint
        let size: CGSize
        let scale: CGFloat

        /// The longest upright line at `x`, in points.
        func run(x: CGFloat, contrast: Int = 60) -> Int { runs(x: [x], contrast: contrast).map(\.count).max() ?? 0 }

        /// The heights, in points, where any of `x` stands out from the popover's ground beside it. The popover's rounded
        /// corners are left out.
        func runs(x: [CGFloat], contrast: Int = 60) -> [Range<Int>] {
            var runs: [Range<Int>] = []
            for y in 24..<Int(size.height - 24) {
                let ground = rgb(2.5, CGFloat(y))
                let differs = x.contains { x in
                    (zip(rgb(x, CGFloat(y)), ground).map { abs($0 - $1) }.max() ?? 0) > contrast
                }
                guard differs else { continue }
                if let last = runs.last, last.upperBound == y {
                    runs[runs.count - 1] = last.lowerBound..<(y + 1)
                } else {
                    runs.append(y..<(y + 1))
                }
            }
            return runs
        }

        /// The darkest channel of any pixel in the content's columns, 0 to 255: the full color of the text there.
        func darkest(rows: Range<Int>) -> Int {
            let columns = stride(from: HaloTokens.Spacing.lg, to: size.width / 2, by: 0.5)
            return rows.flatMap { y in columns.map { x in rgb(x, CGFloat(y)).max() ?? 255 } }.min() ?? 255
        }

        private func rgb(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            let color = bitmap.colorAt(x: Int((origin.x + x) * scale), y: Int((origin.y + y) * scale))?
                .usingColorSpace(.sRGB)
            return [color?.redComponent, color?.greenComponent, color?.blueComponent].map {
                Int((($0 ?? 0) * 255).rounded())
            }
        }
    }

    /// The popover once it draws `ready`, else as it is after 5 s; nil where a window cannot be captured.
    private func picture(of child: NSWindow, until ready: (Picture) -> Bool) async throws -> Picture? {
        let content = try #require(child.contentView)
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while true {
            guard let image = try await captureForCheck(child) else { return nil }
            let frame = content.convert(content.bounds, to: nil)
            let picture = Picture(
                bitmap: NSBitmapImageRep(cgImage: image),
                origin: CGPoint(x: frame.minX, y: child.frame.height - frame.maxY), size: frame.size,
                scale: CGFloat(image.width) / child.frame.width)
            if ready(picture) || ContinuousClock.now >= deadline { return picture }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: Windows

    /// Wide enough to lie behind the whole popover, whose glass shows what is under it.
    private func makeAnchor() throws -> (NSWindow, NSView) {
        let screen = try #require(NSScreen.main).visibleFrame
        let window = NSWindow(
            contentRect: NSRect(x: screen.midX - 350, y: screen.midY - 200, width: 700, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let anchor = NSView(frame: NSRect(x: 80, y: 180, width: 100, height: 40))
        window.contentView?.addSubview(anchor)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return (window, anchor)
    }

    private func popover(of window: NSWindow) throws -> NSWindow {
        let visible = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visible)
        child.makeKey()
        return child
    }

    private func press(_ characters: String, keyCode: UInt16, in window: NSWindow) throws {
        NSApp.sendEvent(try CalendarGridRig.event(keyCode, characters, in: window))
    }
}
