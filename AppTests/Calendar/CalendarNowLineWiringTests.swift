import AppKit
import HaloPlatform
import HaloUI
import Observation
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite struct CalendarNowLineWiringTests {
    @MainActor @Observable fileprivate final class DictationInput {
        var state: DictationState = .idle
    }

    @Test func weekColorsTodayMarkerOnlyWhileListening() async throws {
        _ = NSApplication.shared
        let input = DictationInput()
        let harness = CalendarSectionHarness(
            configure: {
                $0.firstWeekday = 2
                $0.hourHeight = 96
            }, dictationState: { input.state })
        let now = FakeCalendar.date(9, 11, 5)
        harness.clock.now = now
        let section = harness.section
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        host.frame = NSRect(x: 0, y: 0, width: 896, height: 500)
        let document = try await hoursDocument(in: host, ready: { section.now == now })
        // Narrower than 120 pt on a Mac whose scroll bars are always shown.
        let column = try #require(strip(in: host)).configuration.columnWidth
        let rule = try swatch(HaloTokens.Color.rule)
        let session = UUID()
        let listening = DictationState.listening(.pushToTalk, sessionID: session)
        let phases: [(DictationState, ColorToken)] = [
            (.idle, HaloTokens.Color.ink2), (listening, HaloTokens.Color.goldInk),
            (.paused(.pushToTalk, sessionID: session), HaloTokens.Color.ink2), (listening, HaloTokens.Color.goldInk),
            (.finalizing(sessionID: session), HaloTokens.Color.ink2), (.idle, HaloTokens.Color.ink2),
        ]
        for (phase, token) in phases {
            let ink = try swatch(token)
            input.state = phase
            #expect(
                await eventually {
                    host.layoutSubtreeIfNeeded()
                    guard let image = try? bitmap(document) else { return false }
                    let todayEdge = Int(TimeGutterView.width + 2 * column)
                    let y = 11 * 96 + 8
                    let pillHasInk = ((y - 8)...(y + 8)).contains { row in
                        (0..<Int(TimeGutterView.width)).contains { x in matches(ink, in: image, x: x, y: row) }
                    }
                    return matches(ink, in: image, x: todayEdge + 60, y: y)
                        && matches(ink, in: image, x: todayEdge + 3, y: y - 2)
                        && matches(rule, in: image, x: todayEdge - 60, y: y)
                        && pillHasInk
                },
                "Expected today's line, dot and pill to use the same ink during \(phase)")
        }
    }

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
        let document = try await hoursDocument(in: host, ready: { section.now == first })
        let column = try #require(strip(in: host)).configuration.columnWidth

        let hourY = 11 * 96
        let before = try bitmap(document)
        let todayX = TimeGutterView.width + 2.5 * column
        let otherX = TimeGutterView.width + 0.5 * column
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

    private func hoursDocument(in host: NSView, ready: () -> Bool) async throws -> NSHostingView<AnyView> {
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                guard let bounds = strip(in: host)?.documentView?.bounds else { return false }
                return bounds.height == 24 * 96 && bounds.width >= 840 && ready()
            } ? strip(in: host)?.documentView as? NSHostingView<AnyView> : nil)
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
        pixel(bitmap, x: x, y: y)?.redComponent ?? 1
    }

    private func pixel(_ bitmap: NSBitmapImageRep, x: Int, y: Int) -> NSColor? {
        let px = Int(CGFloat(x) * CGFloat(bitmap.pixelsWide) / bitmap.size.width)
        let py = Int(CGFloat(y) * CGFloat(bitmap.pixelsHigh) / bitmap.size.height)
        return bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB)
    }

    private func swatch(_ token: ColorToken) throws -> NSColor {
        let renderer = ImageRenderer(content: token.color.frame(width: 8, height: 8).environment(\.colorScheme, .light))
        let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        return try #require(pixel(image, x: 4, y: 4))
    }

    private func matches(_ ink: NSColor, in bitmap: NSBitmapImageRep, x: Int, y: Int) -> Bool {
        guard let color = pixel(bitmap, x: x, y: y) else { return false }
        return abs(color.redComponent - ink.redComponent) < 0.05
            && abs(color.greenComponent - ink.greenComponent) < 0.05
            && abs(color.blueComponent - ink.blueComponent) < 0.05
    }

    private func gutter(_ bitmap: NSBitmapImageRep, rows: Range<Int>) -> [CGFloat] {
        rows.flatMap { y in (0..<Int(TimeGutterView.width)).map { lightness(bitmap, x: $0, y: y) } }
    }
}
