import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite struct CalendarNowLineWiringTests {
    @Test func weekMovesTheLineAndPillOnTheClockTick() async throws {
        _ = NSApplication.shared
        let harness = CalendarSectionHarness {
            $0.firstWeekday = 2
            $0.hourHeight = 96
        }
        let section = harness.section
        let first = FakeCalendar.date(9, 11, 5)
        let next = FakeCalendar.date(9, 11, 6)
        harness.clock.now = first
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        host.frame = NSRect(x: 0, y: 0, width: 896, height: 500)
        let document = try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                guard let bounds = strip(in: host)?.documentView?.bounds else { return false }
                return bounds.height == 24 * 96 && bounds.width >= 840 && section.now == first
            } ? strip(in: host)?.documentView as? NSHostingView<AnyView> : nil)

        let hourY = 11 * 96
        let before = try bitmap(document)
        let todayX = TimeGutterView.width + 2 * 120 + 60
        let otherX = TimeGutterView.width + 60
        let firstY = hourY + 8
        let nextY = hourY + 10
        #expect(darkness(before, x: Int(todayX), y: firstY) > darkness(before, x: Int(otherX), y: firstY) + 0.15)

        harness.clock.tick(to: next)
        try #require(await eventually { section.now == next })
        #expect(
            await eventually {
                guard let after = try? bitmap(document) else { return false }
                return darkness(after, x: Int(todayX), y: firstY) < darkness(before, x: Int(todayX), y: firstY) - 0.15
                    && darkness(after, x: Int(todayX), y: nextY) > darkness(before, x: Int(todayX), y: nextY) + 0.15
                    && gutter(after, rows: hourY..<(hourY + 25)) != gutter(before, rows: hourY..<(hourY + 25))
            })

        // The off-week control restores the regular hour label, with no pill or horizontal now line.
        let hourLabelRows = (hourY - 7)..<(hourY - 2)
        let pillRows = (hourY + 9)..<(hourY + 20)
        harness.clock.tick(to: FakeCalendar.date(23, 11, 6))
        try #require(await eventually { section.now == harness.clock.now })
        #expect(
            await eventually {
                guard let offWeek = try? bitmap(document) else { return false }
                return darkness(offWeek, x: Int(todayX), y: nextY) < 0.15
                    && gutter(offWeek, rows: hourLabelRows).contains { $0 < 0.8 }
                    && gutter(before, rows: hourLabelRows).allSatisfy { $0 > 0.8 }
                    && gutter(offWeek, rows: pillRows).allSatisfy { $0 > 0.8 }
            })
    }

    private func strip(in view: NSView) -> DayStripScrollView? {
        if let strip = view as? DayStripScrollView { return strip }
        return view.subviews.lazy.compactMap { strip(in: $0) }.first
    }

    private func bitmap(_ view: NSHostingView<AnyView>) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(
            content: view.rootView.frame(width: view.bounds.width, height: view.bounds.height)
                .background(HaloTokens.Color.ground.color).environment(\.colorScheme, .light))
        return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    }

    private func darkness(_ bitmap: NSBitmapImageRep, x: Int, y: Int) -> CGFloat {
        1 - lightness(bitmap, x: x, y: y)
    }

    private func lightness(_ bitmap: NSBitmapImageRep, x: Int, y: Int) -> CGFloat {
        let px = Int(CGFloat(x) * CGFloat(bitmap.pixelsWide) / bitmap.size.width)
        let py = Int(CGFloat(y) * CGFloat(bitmap.pixelsHigh) / bitmap.size.height)
        return bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB)?.redComponent ?? 1
    }

    private func gutter(_ bitmap: NSBitmapImageRep, rows: Range<Int>) -> [CGFloat] {
        rows.flatMap { y in (0..<Int(TimeGutterView.width)).map { lightness(bitmap, x: $0, y: y) } }
    }
}
