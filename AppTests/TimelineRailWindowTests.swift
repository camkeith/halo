import AppKit
import ApplicationServices
import HaloUI
import Testing

@testable import Halo

/// The Timeline rail in the main window at 1,000 by 700 (improve-timeline D2, D3, D7, D8, D9, D11, K1 to K3, K7):
/// where it opens, paging older days without moving what the user reads, Now, Back, follow now, the rail cache,
/// Reduce Motion, the keyboard anchor and VoiceOver focus. The window is driven through `LibraryWindowModel`, so a
/// test can change the state after the window shows; the rail's entries are read by reflection, because AppTests
/// does not import HaloUI with `@testable`.
@Suite(.serialized) @MainActor struct TimelineRailWindowTests {
    @Test func opensWithNowCentered() async throws {
        let host = try await RailHost.shown(RailFixture.days(3))
        defer { host.close() }
        let now = try #require(host.frame(of: RailHost.nowID), "\(host.report)")
        #expect(host.inMiddleThird(now), "now \(now); \(host.report)")
    }

    @Test func shortDayStartsAtTheTop() async throws {
        let host = try await RailHost.shown(RailFixture.days(1, perDay: 2))
        defer { host.close() }
        let ids = host.entryIDs
        #expect(ids.first?.hasPrefix("day:") == true, "\(ids)")
        let first = try #require(host.frame(ofRow: 0), "\(host.report)")
        #expect(abs(first.minY - host.readable.minY) <= 1, "first row \(first); \(host.report)")
    }

    @Test func pastRangeEndsAtTheBottom() async throws {
        var state = RailFixture.days(10)
        let calendar = LibraryFixtures.calendar
        let end = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -5, to: RailFixture.now)!)
        state.lens.range = DateInterval(start: calendar.date(byAdding: .day, value: -7, to: end)!, end: end)
        let host = try await RailHost.shown(state)
        defer { host.close() }
        #expect(!host.entryIDs.contains(RailHost.nowID))
        let last = try #require(host.frame(ofRow: host.entryIDs.count - 1), "\(host.report)")
        #expect(abs(last.maxY - host.readable.maxY) <= 1, "last row \(last); \(host.report)")
    }

    @Test func positioningLoadsNoPage() async throws {
        let host = try await RailHost.shown(RailFixture.days(100, perDay: 10))
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(host.model.state.timelinePageLimit == TimelineRail.pageSize)
        #expect(host.model.state.timelineRail.hasOlder)
    }

    @Test func pagingKeepsTheTopRow() async throws {
        let host = try await RailHost.shown(RailFixture.days(100, perDay: 10))
        defer { host.close() }
        host.scrollToTop()
        let top = try #require(host.topmostID, "\(host.report)")
        try await waitUntil { host.model.state.timelinePageLimit == 2 * TimelineRail.pageSize && host.railTable != nil }
        // Settled: the table holds the new page and the row has held still, so a late move is not missed (#219).
        let frame = try #require(try await host.settledFrame(of: top), "\(host.report)")
        // K1: the entry that was at the top is still there, within one row height.
        #expect(abs(frame.minY - host.readable.minY) <= frame.height, "\(top) at \(frame); \(host.report)")
        #expect(host.model.state.timelinePageLimit == 2 * TimelineRail.pageSize)
    }

    /// A scroll the user makes while a page is added is kept: paging corrects only for the rows added above the
    /// reading row, never back to where that row was (K1).
    @Test func pagingKeepsTheUsersScroll() async throws {
        let host = try await RailHost.shown(RailFixture.days(100, perDay: 10))
        defer { host.close() }
        host.scrollToTop()
        let top = try #require(host.topmostID, "\(host.report)")
        let lead = try #require(host.frame(of: top)).minY - host.readable.minY
        try await waitUntil { host.model.state.timelinePageLimit == 2 * TimelineRail.pageSize && host.railTable != nil }
        // Once the page is above the row (so there is room to scroll up), the user keeps scrolling up, 6 pt a step,
        // while the row heights may still settle.
        try await waitUntil {
            guard let frame = host.frame(of: top) else { return false }
            return abs(frame.minY - host.readable.minY - lead) <= frame.height
        }
        var scrolled: CGFloat = 0
        for _ in 0..<10 {
            host.scroll(toY: host.scrollView.contentView.bounds.minY - 6)
            scrolled += 6
            try await Task.sleep(for: .milliseconds(8))
        }
        try await Task.sleep(for: .milliseconds(500))
        let moved = try #require(host.frame(of: top), "\(host.report)").minY - host.readable.minY - lead
        #expect(abs(moved - scrolled) <= 8, "\(top) moved \(moved) for a \(scrolled) pt scroll; \(host.report)")
    }

    @Test func nowScrollsBack() async throws {
        let host = try await RailHost.shown(RailFixture.days(3))
        defer { host.close() }
        host.scrollToTop()
        try await Task.sleep(for: .milliseconds(300))
        let away = try #require(host.frame(of: RailHost.nowID))
        #expect(!host.inMiddleThird(away), "now did not leave the middle: \(host.report)")
        host.model.state.scrollTimelineToNow()
        // A loaded Mac took longer than a fixed 700 ms once, so wait for the scroll, then see where the row stays.
        try await waitUntil {
            guard let frame = host.frame(of: RailHost.nowID) else { return false }
            return host.inMiddleThird(frame)
        }
        let now = try #require(try await host.settledFrame(of: RailHost.nowID), "\(host.report)")
        #expect(host.inMiddleThird(now), "now \(now); \(host.report)")
    }

    /// Back returns to the rows the user was reading: the entry recorded at the top of the list is at the top again,
    /// and the row at the top of the readable area is where it was.
    @Test func backRestoresTheTopEntry() async throws {
        var state = RailFixture.days(3)
        state.ownedSections = []
        let host = try await RailHost.shown(state)
        defer { host.close() }
        let reading = try #require(host.topmostID, "\(host.report)")
        let offset = try #require(host.frame(of: reading)).minY - host.readable.minY
        let opened = try #require(host.model.state.timelineRail.rowIDs.first)
        let item = try #require(opened.split(separator: ":").last.map(String.init))
        host.model.state.open(.item(.dictation, item))
        try await waitUntil { host.window.title == "Dictation" }
        let top = try #require(host.model.state.timelineTopID, "no top entry recorded")
        host.controller.libraryBack(nil)
        try await waitUntil { host.window.title == "Home" }
        try await Task.sleep(for: .milliseconds(500))
        // The recorded row is whole under the pinned day, not hidden behind it.
        let frame = try #require(host.frame(of: top), "\(host.report)")
        let band = host.readable.minY + RailHost.pinnedBand
        #expect(frame.minY >= band - 1, "\(top) at \(frame), band ends at \(band); \(host.report)")
        #expect(frame.minY - band <= frame.height, "\(top) at \(frame), band ends at \(band); \(host.report)")
        let back = try #require(host.frame(of: reading)).minY - host.readable.minY
        #expect(abs(back - offset) <= frame.height, "\(reading) moved from \(offset) to \(back); \(host.report)")
        // Used once: the next visit opens at now.
        #expect(host.model.state.timelineTopID == nil)
    }

    /// A list built with a recorded entry (Back to a rebuilt list, the past fixtures) opens with that entry whole,
    /// right under the pinned day, and uses it once.
    @Test func restoredEntrySitsUnderThePinnedDay() async throws {
        var state = RailFixture.days(3)
        state.timelineTopID = "dictation:rail-1-3"
        let host = try await RailHost.shown(state)
        defer { host.close() }
        let frame = try #require(host.frame(of: "dictation:rail-1-3"), "\(host.report)")
        let band = host.readable.minY + RailHost.pinnedBand
        #expect(abs(frame.minY - band) <= 1, "row at \(frame), band ends at \(band); \(host.report)")
        #expect(host.model.state.timelineTopID == nil)
    }

    @Test func nowStaysPutWhenRowsArrive() async throws {
        let host = try await RailHost.shown(RailFixture.days(3))
        defer { host.close() }
        let before = try #require(host.frame(of: RailHost.nowID)).minY - host.readable.minY
        let revision = rebuildCount(host.model.state)
        host.model.state.snapshot.dictations += [
            RailFixture.dictation("arrived-1", at: RailFixture.today(hour: 12, minute: 40)),
            RailFixture.dictation("arrived-2", at: RailFixture.today(hour: 13, minute: 10)),
        ]
        #expect(rebuildCount(host.model.state) != revision)
        try await Task.sleep(for: .milliseconds(500))
        let after = try #require(host.frame(of: RailHost.nowID)).minY - host.readable.minY
        #expect(abs(after - before) <= 1, "now moved from \(before) to \(after); \(host.report)")
    }

    /// Reading the past: rows that arrive above the now line do not move the rows on screen, whether the now line is
    /// far away or laid out just past the bottom edge.
    @Test(arguments: [false, true]) func readingThePastStaysPutWhenRowsArrive(nowJustBelow: Bool) async throws {
        let host = try await RailHost.shown(RailFixture.days(3))
        defer { host.close() }
        if nowJustBelow {
            let now = try #require(host.frame(of: RailHost.nowID), "\(host.report)")
            // The rule (the row's middle) 4 pt under the readable area's bottom edge.
            host.scroll(toY: host.scrollView.contentView.bounds.minY + now.midY - 4 - host.readable.maxY)
        } else {
            host.scrollToTop()
        }
        try await Task.sleep(for: .milliseconds(300))
        let top = try #require(host.topmostID, "\(host.report)")
        let before = try #require(host.frame(of: top)).minY - host.readable.minY
        host.model.state.snapshot.dictations += [
            RailFixture.dictation("arrived-1", at: RailFixture.today(hour: 12, minute: 40)),
            RailFixture.dictation("arrived-2", at: RailFixture.today(hour: 13, minute: 10)),
        ]
        try await Task.sleep(for: .milliseconds(500))
        #expect(host.topmostID == top, "\(host.report)")
        let after = try #require(host.frame(of: top)).minY - host.readable.minY
        #expect(abs(after - before) <= 1, "\(top) moved from \(before) to \(after); \(host.report)")
    }

    @Test func scrollingNeverRebuildsTheRail() async throws {
        let host = try await RailHost.shown(RailFixture.days(100, perDay: 10))
        defer { host.close() }
        let revision = rebuildCount(host.model.state)
        let origin = host.scrollView.contentView.bounds.origin.y
        for step in 1...5 {
            host.scroll(toY: origin - CGFloat(step) * 300)
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(rebuildCount(host.model.state) == revision)
        #expect(host.model.state.timelinePageLimit == TimelineRail.pageSize)
    }

    /// Reduce Motion shows every row at once: the window drawn right after it is positioned is the window drawn
    /// after the draw-in bound. The zero delays themselves are `RailMotionTests`' check.
    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        .timeLimit(.minutes(1))
    )
    func reduceMotionDrawsEverythingAtOnce() async throws {
        var state = RailFixture.days(3)
        state.reduceMotion = true
        state.railSeenThrough = nil
        // Light from the first frame, so the ground the ink is measured against is the one drawn.
        let host = try await RailHost.shown(state, settle: false, appearance: .aqua)
        defer { host.close() }
        try await waitUntil { host.railTable != nil }
        let scale = host.window.backingScaleFactor
        let column = host.scrollView.convert(host.scrollView.bounds, to: nil)
        let height = host.window.frame.height
        // The list under the toolbar and the Lens bar, short of the trailing edge where an overlay scroller may flash.
        let xs = Array(stride(from: Int((column.minX + 24) * scale), to: Int((column.maxX - 24) * scale), by: 2))
        let ys = Array(
            stride(from: Int((height - column.maxY + 150) * scale), to: Int((height - column.minY - 8) * scale), by: 2))
        let token = HaloTokens.Color.ground.value(for: .aqua)
        let ground = [token >> 16 & 0xff, token >> 8 & 0xff, token & 0xff].map { CGFloat($0) / 255 }
        func delta(_ a: NSColor, _ b: [CGFloat]) -> CGFloat {
            max(abs(a.redComponent - b[0]), abs(a.greenComponent - b[1]), abs(a.blueComponent - b[2]))
        }
        // Ink: samples well away from the ground. A row still fading in has less of it; a capture can sit a pixel
        // off the last one, so the counts are compared rather than the pixels.
        func ink(_ bitmap: NSBitmapImageRep) -> Int {
            var count = 0
            for y in ys {
                for x in xs where bitmap.colorAt(x: x, y: y).map({ delta($0, ground) > 0.12 }) ?? false { count += 1 }
            }
            return count
        }
        // The first frame the list is drawn in: the capture after the opening scroll has applied and the list shows.
        var first = 0
        var shown: NSBitmapImageRep?
        for _ in 0..<40 {
            let bitmap = NSBitmapImageRep(cgImage: try await WindowSnapshot.capture(host.window))
            first = ink(bitmap)
            shown = bitmap
            if first >= Self.rowsInk { break }
        }
        #expect(first >= Self.rowsInk, "the list never drew")
        try await Task.sleep(for: .milliseconds(600))
        let settled = NSBitmapImageRep(cgImage: try await WindowSnapshot.capture(host.window))
        let later = ink(settled)
        if abs(later - first) > later / 50 {
            for (name, bitmap) in [("first", shown), ("later", settled)] {
                let url = FileManager.default.temporaryDirectory.appending(path: "rail-reduce-motion-\(name).png")
                try? bitmap?.representation(using: .png, properties: [:])?.write(to: url)
            }
        }
        #expect(
            abs(later - first) <= later / 50,
            "ink \(first) on the first drawn frame, \(later) after the draw-in bound; captures in \(FileManager.default.temporaryDirectory.path())"
        )
    }

    /// Ink that only drawn rows reach: the empty list under the Lens bar measures a few hundred samples, a column of
    /// rows over ten thousand.
    private static let rowsInk = 2_000

    @Test func arrowFromEmptySelectsTheLatestRow() async throws {
        let host = try await RailHost.shown(RailFixture.days(3))
        defer { host.close() }
        #expect(host.model.state.selection.isEmpty)
        host.window.makeKeyAndOrderFront(nil)
        host.window.makeFirstResponder(host.table)
        host.post(keyCode: 125, character: NSDownArrowFunctionKey)
        try await waitUntil { !host.model.state.selection.isEmpty }
        let latest = try #require(host.model.state.timelineRail.rowIDs.last)
        #expect(host.model.state.selection == [latest])
    }

    @Test func subsequentTimelineArrowsMoveTheSelection() async throws {
        let host = try await RailHost.shown(RailFixture.days(3, perDay: 1))
        defer { host.close() }
        let rows = host.model.state.timelineRail.rowIDs
        let latest = try #require(rows.last)
        let previous = try #require(rows.dropLast().last)
        try #require(host.model.state.selection.isEmpty)
        host.window.makeKeyAndOrderFront(nil)
        try #require(host.window.makeFirstResponder(host.table))

        host.post(keyCode: 125, character: NSDownArrowFunctionKey)
        try await waitUntil { host.model.state.selection == [latest] }
        host.post(keyCode: 126, character: NSUpArrowFunctionKey)
        try await waitUntil { host.model.state.selection != [latest] }
        try #require(host.model.state.selection == [previous])
        host.post(keyCode: 125, character: NSDownArrowFunctionKey)
        try await waitUntil { host.model.state.selection == [latest] }
    }

    /// VoiceOver starts at now: the now line is one element, labeled "Now" with the time as its value, in the middle
    /// of the list after open and after Scroll to Now. SwiftUI moves the VoiceOver cursor to it through
    /// `@AccessibilityFocusState`, which only acts while VoiceOver runs; an in-process AX client sees neither the
    /// focus nor a focus announcement, so the cursor move itself is part of the real-app check (task 9.3).
    @Test(.enabled(if: AXIsProcessTrusted())) func voiceOverStartsAtNow() async throws {
        let host = try await RailHost.shown(RailFixture.days(3))
        defer { host.close() }
        let identifier = "rail-focus-\(UUID().uuidString)"
        host.window.setAccessibilityIdentifier(identifier)
        // The first read connects the client; under load the tree can take a few reads to fill in.
        var nows: [AXNode] = []
        let nowDeadline = ContinuousClock.now + waitLimit(.seconds(5))
        while nows.isEmpty && host.window.isOnActiveSpace, ContinuousClock.now < nowDeadline {
            try await Task.sleep(for: .milliseconds(250))
            nows = AXTree.read(windowIdentifier: identifier).filter {
                $0.label == "Now" && $0.role != "AXRow" && $0.role != "AXCell"
            }
        }
        let frame = try #require(host.frame(of: RailHost.nowID))
        #expect(host.inMiddleThird(frame), "now \(frame); \(host.report)")
        // The Lens bar's Now shows only while the now line is out of view (D9).
        let scrollToNow = { AXTree.read(windowIdentifier: identifier).filter { $0.label == "Scroll to Now" } }
        let shownInView = scrollToNow()
        host.scrollToTop()
        var shown: [AXNode] = []
        let shownDeadline = ContinuousClock.now + waitLimit(.seconds(5))
        while shown.isEmpty && host.window.isOnActiveSpace, ContinuousClock.now < shownDeadline {
            try await Task.sleep(for: .milliseconds(250))
            shown = scrollToNow()
        }
        // The AX tree lists only windows on the active Space (fix-test-stability).
        withOffSpaceKnownIssue(host.window) {
            #expect(nows.count == 1, "\(nows.map(\.path))")
            let now = try #require(nows.first, "no now element")
            #expect(now.value == LibraryFormat.time(RailFixture.now, calendar: LibraryFixtures.calendar))
            #expect(shownInView.isEmpty, "Now shown while now is in view")
            #expect(shown.count == 1, "\(shown.map(\.path))")
        }
    }
}

/// The rail's revision, read by reflection (it is internal to HaloUI).
@MainActor private func rebuildCount(_ state: LibraryWindowState) -> Int? {
    Mirror(reflecting: state).children.first { $0.label == "railRevision" }?.value as? Int
}

/// Dictation fixtures for the rail: Friday 4 December 2026 at 13:30 in Los Angeles, with `perDay` dictations half an
/// hour apart from 08:00 on each of `days` days ending today.
@MainActor enum RailFixture {
    static let now = LibraryFixtures.calendar.date(
        from: DateComponents(year: 2026, month: 12, day: 4, hour: 13, minute: 30))!

    static func today(hour: Int, minute: Int) -> Date {
        LibraryFixtures.calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: hour, minute: minute))!
    }

    static func dictation(_ id: String, at date: Date) -> HaloUI.LibraryItem {
        HaloUI.LibraryItem(
            id: id, title: "Dictation", createdAt: date, kind: .dictation,
            preview: "Dictation \(id) for the rail window checks.", appName: "Mail", audioMilliseconds: 3_000)
    }

    static func days(_ days: Int, perDay: Int = 8) -> LibraryWindowState {
        let calendar = LibraryFixtures.calendar
        var items: [HaloUI.LibraryItem] = []
        for day in 0..<days {
            let start = calendar.date(byAdding: .day, value: -day, to: today(hour: 8, minute: 0))!
            for index in 0..<perDay {
                items.append(dictation("rail-\(day)-\(index)", at: start.addingTimeInterval(Double(index) * 1_800)))
            }
        }
        var state = LibraryFixtures.shipped()
        state.snapshot = LibrarySnapshot(dictations: items)
        state.fixedNow = now
        return state
    }
}

/// The main window on a `LibraryWindowModel`, with no saved frame, at 1,000 by 700.
@MainActor struct RailHost {
    static let nowID = "now"
    /// `RailViewport.pinnedBand`: the band the pinned day covers under the Lens bar.
    static let pinnedBand: CGFloat = 36

    let model: LibraryWindowModel
    let controller: MainWindowController
    var window: NSWindow { controller.window }

    /// Shows `state` and waits until the rail is positioned (it records the newest row it has drawn); `settle`
    /// waits for layout to finish as well.
    static func shown(
        _ state: LibraryWindowState, settle: Bool = true, appearance: NSAppearance.Name? = nil
    ) async throws -> RailHost {
        let model = LibraryWindowModel(
            store: nil, registry: state.registry, defaults: LibraryTestStore.defaults(),
            calendar: LibraryFixtures.calendar)
        model.state = state
        let controller = MainWindowController(model: model)
        let window = controller.window
        window.setFrameAutosaveName("")
        window.setFrame(NSRect(x: 0, y: 0, width: 1_000, height: 700), display: false)
        window.center()
        // No opening zoom, so a capture never catches the window mid-animation.
        window.animationBehavior = .none
        if let appearance { window.appearance = NSAppearance(named: appearance) }
        window.orderFront(nil)
        let host = RailHost(model: model, controller: controller)
        try await waitUntil { model.state.railSeenThrough != nil && host.railTable != nil }
        if settle { try await Task.sleep(for: .milliseconds(400)) }
        return host
    }

    func close() { window.close() }

    /// The rail's list: the table that draws one row per rail entry, once it has taken the rail's rows.
    var railTable: NSTableView? {
        let count = entryIDs.count
        return descendantViews(of: window.contentView!).lazy.compactMap { $0 as? NSTableView }
            .first { $0.numberOfRows == count }
    }

    /// The rail's table, or an empty one while the list is between rails, so a check fails instead of crashing.
    var table: NSTableView { railTable ?? NSTableView() }

    var scrollView: NSScrollView { table.enclosingScrollView ?? NSScrollView() }

    /// The rail's entry ids in drawing order.
    var entryIDs: [String] {
        let entries = Mirror(reflecting: model.state.timelineRail).descendant("entries") as? [Any] ?? []
        return entries.compactMap { Mirror(reflecting: $0).descendant("id") as? String }
    }

    /// The part of the table's visible rect under the toolbar and the Lens bar.
    var readable: CGRect {
        let visible = table.visibleRect
        let insets = scrollView.contentInsets
        return CGRect(
            x: visible.minX, y: visible.minY + insets.top, width: visible.width,
            height: visible.height - insets.top - insets.bottom)
    }

    func frame(ofRow row: Int) -> CGRect? {
        guard row >= 0, row < table.numberOfRows else { return nil }
        return table.rect(ofRow: row)
    }

    func frame(of id: String) -> CGRect? {
        entryIDs.firstIndex(of: id).flatMap(frame(ofRow:))
    }

    /// `id`'s frame once it and the scroll offset have held still for 300 ms: the paging correction has ended and no
    /// row above it is still being measured. Nil, with an issue, if that does not happen within five seconds.
    func settledFrame(of id: String) async throws -> CGRect? {
        let clock = ContinuousClock()
        var last: (frame: CGRect, offset: CGFloat)?
        var since = clock.now
        var settled: CGRect?
        try await waitUntil {
            guard let frame = frame(of: id) else { return false }
            let offset = scrollView.contentView.bounds.minY
            if let last, abs(last.frame.minY - frame.minY) <= 0.5, abs(last.offset - offset) <= 0.5 {
                guard since.duration(to: clock.now) >= .milliseconds(300) else { return false }
                settled = frame
                return true
            }
            last = (frame, offset)
            since = clock.now
            return false
        }
        return settled
    }

    /// The entry whose row holds the top of the readable area.
    var topmostID: String? {
        let ids = entryIDs
        let row = table.row(at: CGPoint(x: readable.midX, y: readable.minY + 1))
        return row >= 0 && row < ids.count ? ids[row] : nil
    }

    func inMiddleThird(_ frame: CGRect) -> Bool {
        let third = readable.height / 3
        return frame.midY >= readable.minY + third && frame.midY <= readable.maxY - third
    }

    func scroll(toY y: CGFloat) {
        let clip = scrollView.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    func scrollToTop() { scroll(toY: -scrollView.contentInsets.top) }

    /// Posts a key down and up through the application, as a key press arrives.
    func post(keyCode: UInt16, character: Int) {
        let text = UnicodeScalar(UInt32(character)).map { String(Character($0)) } ?? ""
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.numericPad, .function],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: keyCode)
            else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    var report: String {
        let ids = entryIDs
        let rows = table.rows(in: readable)
        let shown = (rows.location..<min(ids.count, rows.location + rows.length)).map { ids[$0] }
        return
            "readable \(NSStringFromRect(readable)), insets \(scrollView.contentInsets), rows \(table.numberOfRows) of \(ids.count) entries, shown \(shown.prefix(4))...\(shown.suffix(3))"
    }
}

@MainActor private func descendantViews(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendantViews(of: $0) }
}
