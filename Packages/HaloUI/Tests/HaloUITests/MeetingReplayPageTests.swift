import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// Who moves the page and who has its keys while a meeting plays (add-meeting-replay D5). In the reader's suite, for its
/// helpers and because both set the process-wide motion switch. No window is ordered front.
extension MeetingReplayReaderTests {
    /// Counts as the key window without being on screen, so SwiftUI hands out the keys it gets.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { true }

        func press(_ code: UInt16, _ key: Int, _ modifiers: NSEvent.ModifierFlags = []) {
            let characters = String(UnicodeScalar(key)!)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                sendEvent(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: code == 49 ? [] : modifiers.union(.function),
                        timestamp: 0,
                        windowNumber: windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
            }
        }

        func space() { press(49, 32) }

        /// AppKit drops mouse events for a window that is not on screen, so this does what it does with one: the view
        /// under the pointer takes the focus if it can, then it gets the click.
        func click(_ point: NSPoint) throws {
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0)!
            }
            let hit = try #require(contentView?.superview?.hitTest(point))
            if hit !== firstResponder, hit.acceptsFirstResponder { makeFirstResponder(hit) }
            hit.mouseDown(with: event(.leftMouseDown))
            hit.mouseUp(with: event(.leftMouseUp))
        }
    }

    /// Every place the page goes to.
    @MainActor private final class Places: NSObject {
        private(set) var ys: [CGFloat] = []
        private let clip: NSClipView

        init(_ clip: NSClipView) {
            self.clip = clip
            super.init()
            NotificationCenter.default.addObserver(
                self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: clip)
        }

        @objc private func moved() { if ys.last != clip.bounds.minY { ys.append(clip.bounds.minY) } }
    }

    /// The reader's clock on a driven page: it moves only with the page's frames.
    private final class FrameClock: @unchecked Sendable {
        var now = 0.0
    }

    /// A meeting page that plays, above a player's height.
    @MainActor private final class Page {
        let reader: MeetingReplayReader
        /// Nil on a page whose reader keeps the Mac's time.
        private let clock: FrameClock?
        let window: KeyWindow
        let host: NSHostingView<AnyView>
        var seconds = 0.5
        var toggles = 0

        /// The one on the page now: another root view brings its own.
        var scroll: NSScrollView { all(NSScrollView.self, in: host)[0] }
        var y: CGFloat { scroll.contentView.bounds.minY }
        var texts: [ReadingTextView] { all(ReadingTextView.self, in: host) }

        init(
            _ segments: [MeetingSegmentInput], cited: String? = nil, summary: MeetingSummaryViewState? = nil,
            tab: MeetingTab? = nil, reached: Int? = nil, inset: CGFloat = 90,
            mouseIsDown: @escaping () -> Bool = { false }, chapters: MeetingChapterStrip? = nil, room: Bool? = nil,
            driven: Bool = false
        ) throws {
            let clock = driven ? FrameClock() : nil
            self.clock = clock
            reader = MeetingReplayReaderTests.reader(
                Array(segments.prefix(reached ?? segments.count)), mouseIsDown: mouseIsDown,
                now: clock.map { clock in { clock.now } } ?? { ProcessInfo.processInfo.systemUptime })
            host = NSHostingView(
                rootView: Self.view(
                    segments, reader: reader, cited: cited, summary: summary, tab: tab, inset: inset,
                    chapters: chapters, room: room))
            window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try #require(!all(NSScrollView.self, in: host).isEmpty)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            reader.toggle = { [weak self] in self?.toggles += 1 }
            reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        }

        static func view(
            _ segments: [MeetingSegmentInput], reader: MeetingReplayReader, cited: String? = nil,
            summary: MeetingSummaryViewState? = nil, tab: MeetingTab? = nil, inset: CGFloat = 90,
            chapters: MeetingChapterStrip? = nil, room: Bool? = nil
        ) -> AnyView {
            AnyView(
                MeetingView(
                    state: state(segments), actions: MeetingViewActions(), citedSegmentID: cited, summary: summary,
                    tab: tab, replay: reader, chapters: chapters, chapterRoom: room ?? (chapters != nil)
                )
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: inset) })
        }

        /// Frames for a while, with the call going on.
        func play(for time: Double) async throws {
            let end = ProcessInfo.processInfo.systemUptime + time
            while ProcessInfo.processInfo.systemUptime < end {
                seconds += 0.01
                clock?.now += Self.frame
                reader.advance(to: seconds)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        func settles(_ done: () -> Bool) async throws -> Bool {
            try await settle(host) {
                seconds += 0.01
                clock?.now += Self.frame
                reader.advance(to: seconds)
                return done()
            }
        }

        /// How far a driven page's clock moves in a frame: the reader's next scroll comes 5 frames after the last.
        static let frame = 0.1

        /// Plays from the playhead at line `index` until that line is on the page, on a driven page and without
        /// motion: the reader's scrolls come after a number of frames and land at once, so the page gets there
        /// however slowly a loaded Mac runs the frames. Reduce Motion is as it was afterwards.
        func reach(_ index: Int) async throws -> Bool {
            precondition(clock != nil, "a driven page")
            let motion = PlayerMotion.override
            PlayerMotion.override = true
            defer { PlayerMotion.override = motion }
            seek(to: Double(index) * 4 + 0.5, 1)
            return try await frames {
                seconds += 0.01
                clock?.now += Self.frame
                reader.advance(to: seconds)
                return shows(index)
            }
        }

        /// Runs frames until `done`, at most `limit` of them. A driven page waits by frames, never by time: other
        /// suites that hold the main actor on a loaded Mac make the wait longer, never shorter.
        func frames(_ limit: Int = 1_000, until done: () -> Bool) async throws -> Bool {
            for _ in 0..<limit {
                host.layoutSubtreeIfNeeded()
                if done() { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        /// One frame of a driven page (audit round 2): the playhead and the reader's clock move.
        func tick(_ step: Double) {
            seconds += step
            clock?.now += Self.frame
            reader.advance(to: seconds)
        }

        func seek(to seconds: Double, _ seeks: Int) {
            self.seconds = seconds
            reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: seeks)
        }

        /// Where the player begins.
        var bottom: CGFloat { scroll.contentView.frame.maxY - scroll.contentInsets.bottom }

        func shows(_ index: Int) -> Bool { MeetingReplayReaderTests.shows(index, in: scroll) }

        var focusIsOnThePage: Bool { window.firstResponder.map { !($0 is NSText) && $0 !== window } ?? false }
    }

    private static func call(_ count: Int) -> [MeetingSegmentInput] {
        segments(
            (0..<count).map {
                "Segment \($0) " + String(repeating: "with a few more words ", count: $0 % 7 + 1)
            })
    }

    /// Runs with AppKit's process-wide flags for an assistive client, as `PlateAccessibilityTests` does.
    private static func assisted<T>(_ host: NSView, _ body: ([NSObject]) throws -> T) rethrows -> T {
        func tree(_ element: NSObject, _ depth: Int = 0) -> [NSObject] {
            let children = depth < 40 ? value(element, "accessibilityChildren") as? [Any] ?? [] : []
            return [element] + children.compactMap { $0 as? NSObject }.flatMap { tree($0, depth + 1) }
        }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        host.layoutSubtreeIfNeeded()
        return try body(tree(host))
    }

    private static func value(_ element: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
    }

    // MARK: The chapter title

    private static let chapter = MeetingChapter(
        startMilliseconds: 600_000, endMilliseconds: 900_000, title: "Thermal", source: .topic)

    /// Waits until nothing is left to move the page: the reader has no scroll of its own running and no layout after
    /// a resize pending, and a layout pass driven here moves neither the page nor its content, on three polls in a row
    /// (a target the reader set on the last frame reaches the page on the poll after it). It waits on that, by frames,
    /// never on the page holding still for a time: other suites can hold the main actor for seconds on a loaded Mac.
    /// The playhead is not moved meanwhile, so no new line starts.
    private static func holdsStill(_ page: Page) async throws -> Bool {
        var rest = 0
        return try await page.frames {
            let y = page.y
            let height = page.scroll.documentView?.frame.height
            page.host.layoutSubtreeIfNeeded()
            let still =
                page.reader.isAtRest && abs(page.y - y) < 1 && page.scroll.documentView?.frame.height == height
            rest = still ? rest + 1 : 0
            return rest >= 3
        }
    }

    /// Where a line stands in the scroll view.
    private static func place(of index: Int, in page: Page) -> CGFloat? {
        page.texts.first { $0.string.hasPrefix("Segment \(index) ") && !$0.isHiddenOrHasHiddenAncestor }
            .map { $0.convert($0.bounds, to: page.scroll).minY }
    }

    /// The strip keeps its room once the meeting has chapters, so a title that comes on Play moves no line: with
    /// following off nothing under the reader moves, and with following on the reader goes on following.
    @Test(arguments: [false, true]) func theTitleComingMovesNoLine(_ following: Bool) async throws {
        let empty = MeetingChapterStrip(hasChapters: true, current: nil)
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, chapters: empty, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        // Following off before the wait, so only a layout could still move the page.
        if !following { page.reader.userScrolled() }
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 50, in: page))
        let y = page.y
        page.host.rootView = Page.view(
            segments, reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter))
        page.host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        page.host.layoutSubtreeIfNeeded()
        if following {
            try await page.play(for: 0.8)
            #expect(page.reader.isFollowing)
        } else {
            #expect(abs(page.y - y) < 1)
            #expect(abs((Self.place(of: 50, in: page) ?? .infinity) - before) < 1)
        }
    }

    /// Chapters that arrive while the meeting plays (a summary written while it plays) give the strip its room; the
    /// page goes on following.
    @Test func chaptersArrivingWhilePlayingKeepFollowing() async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: true, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        try #require(try await Self.holdsStill(page))
        #expect(page.reader.isFollowing)
        page.host.rootView = Page.view(
            segments, reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter))
        try await page.play(for: 1.2)
        #expect(page.reader.isFollowing)
        #expect(try await page.settles { page.shows(50) || page.shows(51) })
    }

    /// The title is a heading on the Transcript tab only, and the strip is drawn only with chapters.
    @Test func theTitleShowsOnlyOnTheTranscriptTab() throws {
        let strip = MeetingChapterStrip(hasChapters: true, current: Self.chapter)
        func titles(_ tab: MeetingTab, _ strip: MeetingChapterStrip?) throws -> Int {
            let page = try Page(Self.call(3), summary: MeetingSummaryViewState(), tab: tab, chapters: strip)
            defer { page.window.close() }
            return Self.assisted(page.host) { elements in
                elements.count { (Self.value($0, "accessibilityLabel") as? String) == "Thermal" }
            }
        }
        #expect(try titles(.transcript, strip) >= 1)
        #expect(try titles(.summary, strip) == 0)
        #expect(try titles(.transcript, MeetingChapterStrip(hasChapters: false, current: Self.chapter)) == 0)
        #expect(try titles(.transcript, nil) == 0)
    }

    /// The room never goes once a page has it, and comes when it is offered later (the final pass finished on the open
    /// page): a line under the reader keeps its place each time, and the strip shows the chapter.
    @Test(arguments: [false, true]) func theRoomComesOnceAndNeverGoes(_ opensWithRoom: Bool) async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: opensWithRoom, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        page.reader.userScrolled()
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 50, in: page))
        let strip = MeetingChapterStrip(hasChapters: true, current: Self.chapter)
        for room in [!opensWithRoom, opensWithRoom] {
            page.host.rootView = Page.view(segments, reader: page.reader, tab: .transcript, chapters: strip, room: room)
            page.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            page.host.layoutSubtreeIfNeeded()
            let after = try #require(Self.place(of: 50, in: page))
            #expect(abs(after - before) < 1, "line 50 moved from \(before) to \(after) with room \(room)")
            let titles = Self.assisted(page.host) { elements in
                elements.count { (Self.value($0, "accessibilityLabel") as? String) == "Thermal" }
            }
            #expect(titles > 0)
        }
    }

    /// Written by the probe workflow, never committed to the fix branch.
    private static func probeAX(_ on: Bool) {
        let app = NSApplication.shared
        if on { app.setValue(true, forKey: "accessibilityEnabled") }
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: on))
        if !on { app.setValue(false, forKey: "accessibilityEnabled") }
    }

    private static func probeWalk(_ element: NSObject, _ depth: Int = 0) -> [NSObject] {
        let children = depth < 40 ? value(element, "accessibilityChildren") as? [Any] ?? [] : []
        return [element] + children.compactMap { $0 as? NSObject }.flatMap { probeWalk($0, depth + 1) }
    }

    @Test(
        arguments: [false, true],
        ["exact", "nolabels", "layout", "yield", "sleep", "flags", "none", "kept", "keptyield", "keptnone"])
    func probeRoom(_ opensWithRoom: Bool, _ way: String) async throws {
        let kept = way.hasPrefix("kept")
        if kept { Self.probeAX(true) }
        defer { if kept { Self.probeAX(false) } }
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: opensWithRoom, driven: true)
        defer { page.window.close() }
        var shot = 0
        func say(_ what: String) {
            let line = page.texts.filter { $0.string.hasPrefix("Segment 50 ") }.map { view -> String in
                var up: NSView? = view
                while let next = up, !next.isHidden { up = next.superview }
                let hidden = up.map { "\(type(of: $0))" } ?? "no"
                return "\(view.convert(view.bounds, to: page.scroll).minY) hidden=\(hidden) window=\(view.window != nil)"
            }
            let shown = page.texts.filter { !$0.isHiddenOrHasHiddenAncestor }
                .map { (Int($0.string.split(separator: " ")[1]) ?? -1, $0.convert($0.bounds, to: page.scroll).minY) }
                .sorted { $0.0 < $1.0 }
            let onPage = shown.filter { $0.1 > -40 && $0.1 < page.bottom }
            let first = onPage.first ?? (-1, -1)
            let last = onPage.last ?? (-1, -1)
            let focus = page.window.firstResponder.map { "\(type(of: $0))" } ?? "nil"
            let height = page.scroll.documentView?.frame.height ?? -1
            var fields: [String] = ["PROBE \(opensWithRoom) \(way) \(what):"]
            fields.append("y=\(page.y) top=\(page.scroll.contentInsets.top) height=\(height)")
            fields.append("scrolls=\(Self.all(NSScrollView.self, in: page.host).count) texts=\(page.texts.count)")
            fields.append("line50=\(line) shown=\(shown.first?.0 ?? -1)...\(shown.last?.0 ?? -1)")
            fields.append("onPage=\(first.0)@\(first.1)...\(last.0)@\(last.1)")
            fields.append("following=\(page.reader.isFollowing) focus=\(focus)")
            print(fields.joined(separator: " "))
        }
        func picture(_ what: String) {
            guard let dir = ProcessInfo.processInfo.environment["PROBE_SHOTS"],
                let rep = page.host.bitmapImageRepForCachingDisplay(in: page.host.bounds)
            else { return }
            page.host.cacheDisplay(in: page.host.bounds, to: rep)
            shot += 1
            let name = "\(opensWithRoom)-\(way)-\(shot)-\(what).png"
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: dir).appending(path: name))
        }
        func titles(_ elements: [NSObject]) -> Int {
            elements.count { (Self.value($0, "accessibilityLabel") as? String) == "Thermal" }
        }
        try #require(try await page.reach(50))
        say("reached")
        page.reader.userScrolled()
        try #require(try await Self.holdsStill(page))
        say("still")
        picture("still")
        let strip = MeetingChapterStrip(hasChapters: true, current: Self.chapter)
        for (turn, room) in [!opensWithRoom, opensWithRoom, false].enumerated() {
            page.host.rootView = Page.view(segments, reader: page.reader, tab: .transcript, chapters: strip, room: room)
            page.host.layoutSubtreeIfNeeded()
            say("\(turn) laid out")
            // As the test does: the run loop has the page to itself for 300 ms.
            try await Task.sleep(for: .milliseconds(300))
            say("\(turn) after 300 ms")
            page.host.layoutSubtreeIfNeeded()
            say("\(turn) laid out again")
            if turn == 1 {
                // What a person sees from here on, when nobody touches the page.
                for step in 1...20 {
                    try await Task.sleep(for: .milliseconds(50))
                    page.host.layoutSubtreeIfNeeded()
                    if step == 1 || step == 5 || step == 20 { say("1 waited \(step * 50) ms") }
                }
                picture("waited")
            }
            switch way {
            case "exact", "layout", "yield", "sleep":
                let count = Self.assisted(page.host) { titles($0) }
                print("PROBE \(opensWithRoom) \(way) \(turn) titles=\(count)")
            case "nolabels":
                _ = Self.assisted(page.host) { $0.count }
            case "flags":
                Self.probeAX(true)
                page.host.layoutSubtreeIfNeeded()
                Self.probeAX(false)
            case "kept", "keptyield":
                page.host.layoutSubtreeIfNeeded()
                print("PROBE \(opensWithRoom) \(way) \(turn) titles=\(titles(Self.probeWalk(page.host)))")
            default: break
            }
            say("\(turn) walked")
            if way == "layout" { page.host.layoutSubtreeIfNeeded() }
            if way.hasSuffix("yield") { await Task.yield() }
            if way == "sleep" { try await Task.sleep(for: .milliseconds(50)) }
        }
        // The person's next wheel, then Jump to Playing.
        let wheel = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0))
        page.scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        try await page.play(for: 0.5)
        say("wheeled")
        page.reader.jumpToPlaying()
        let back = try await page.frames(200) {
            page.tick(0.001)
            return page.shows(50) || page.shows(51)
        }
        say("jumped back=\(back)")
        picture("jumped")
    }

    /// The same test with the accessibility walk only at the end.
    @Test(arguments: [false, true]) func candidateRoom(_ opensWithRoom: Bool) async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: opensWithRoom, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        page.reader.userScrolled()
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 50, in: page))
        let strip = MeetingChapterStrip(hasChapters: true, current: Self.chapter)
        for room in [!opensWithRoom, opensWithRoom, false] {
            page.host.rootView = Page.view(segments, reader: page.reader, tab: .transcript, chapters: strip, room: room)
            page.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            page.host.layoutSubtreeIfNeeded()
            let after = try #require(Self.place(of: 50, in: page))
            #expect(abs(after - before) < 1, "line 50 moved from \(before) to \(after) with room \(room)")
        }
        let titles = Self.assisted(page.host) { elements in
            elements.count { (Self.value($0, "accessibilityLabel") as? String) == "Thermal" }
        }
        #expect(titles > 0)
    }

    enum Finish: CaseIterable, Sendable { case following, cited, top }

    /// The final pass finishes on an open page and the room comes: a followed line and a cited line keep their place
    /// (the page moves down by the room with its content), and following goes on. A page at its top stays there, so
    /// its header moves down once with the rest of the finished page.
    @Test(arguments: Finish.allCases) func theRoomAtTheFinishKeepsTheLine(_ finish: Finish) async throws {
        let segments = Self.call(300)
        let cited = finish == .cited ? "s120" : nil
        let page = try Page(segments, cited: cited, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        let line: Int
        switch finish {
        case .following:
            line = 50
            try #require(try await page.reach(50))
        case .cited:
            line = 120
            page.reader.update(isAvailable: true, isEngaged: false, isPlaying: false, rate: 1, seeks: 0)
        case .top:
            line = 0
            page.reader.update(isAvailable: true, isEngaged: false, isPlaying: false, rate: 1, seeks: 0)
        }
        try #require(try await Self.holdsStill(page))
        try #require(page.shows(line))
        let before = try #require(Self.place(of: line, in: page))
        let y = page.y
        page.host.rootView = Page.view(
            segments, reader: page.reader, cited: cited, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter), room: true)
        page.host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        page.host.layoutSubtreeIfNeeded()
        let after = try #require(Self.place(of: line, in: page))
        let room = MeetingChapterTitleStrip.height
        if finish == .top {
            #expect(abs(page.y - (y - room)) < 1, "the page went from \(y) to \(page.y), not to its new top")
            #expect(abs(after - before - room) < 1, "the header moved from \(before) to \(after)")
        } else {
            #expect(abs(page.y - y) < 1, "the page moved from \(y) to \(page.y)")
            #expect(abs(after - before) < 1, "line \(line) moved from \(before) to \(after)")
        }
        if finish == .following {
            #expect(page.reader.isFollowing)
            try await page.play(for: 0.5)
            #expect(page.reader.isFollowing)
            #expect(page.shows(50) || page.shows(51))
        }
    }

    /// A page with no room has nothing above its header: it lays out as a meeting page did before chapters.
    @Test func aPageWithoutTheRoomHasNoBand() throws {
        func top(_ room: Bool) throws -> CGFloat {
            let page = try Page(Self.call(5), tab: .transcript, room: room)
            defer { page.window.close() }
            return try #require(Self.place(of: 0, in: page))
        }
        #expect(try top(true) - top(false) == 34)
    }

    // MARK: Audit attacks on the chapter strip

    /// A summary written while the person reads the transcript (nothing playing, following off) gives the meeting
    /// chapters: the strip takes its room. Does a line under the reader move? With and without Reduce Motion.
    @Test(arguments: [false, true]) func auditChaptersArrivingWhileReadingMoveNoLine(_ reduceMotion: Bool) async throws
    {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: true, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        try #require(try await Self.holdsStill(page))
        page.reader.userScrolled()
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        let before = try #require(Self.place(of: 50, in: page))
        page.host.rootView = Page.view(
            segments, reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: nil))
        page.host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        page.host.layoutSubtreeIfNeeded()
        let after = try #require(Self.place(of: 50, in: page))
        #expect(abs(after - before) < 1, "line 50 moved from \(before) to \(after)")
    }

    /// A meeting opened at a cited line on the Transcript tab, before its audio is ready: when the audio is ready the
    /// strip takes its room. Does the cited line move?
    @Test func auditTheCitedLineStaysWhenTheAudioBecomesReady() async throws {
        let segments = Self.call(300)
        let page = try Page(segments, cited: "s120", tab: .transcript, room: true)
        defer { page.window.close() }
        page.reader.update(isAvailable: true, isEngaged: false, isPlaying: false, rate: 1, seeks: 0)
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 120, in: page))
        page.host.rootView = Page.view(
            segments, reader: page.reader, cited: "s120", tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: nil))
        page.host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        page.host.layoutSubtreeIfNeeded()
        let after = try #require(Self.place(of: 120, in: page))
        #expect(abs(after - before) < 1, "cited line 120 moved from \(before) to \(after)")
    }

    /// Summarize Again gives one topic, or Undo takes the topics away, while the person reads: the strip goes.
    @Test func auditChaptersGoingAwayWhileReadingMoveNoLine() async throws {
        let segments = Self.call(300)
        let page = try Page(
            segments, tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        try #require(try await Self.holdsStill(page))
        page.reader.userScrolled()
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        let before = try #require(Self.place(of: 50, in: page))
        page.host.rootView = Page.view(segments, reader: page.reader, tab: .transcript, chapters: nil)
        page.host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        page.host.layoutSubtreeIfNeeded()
        let after = try #require(Self.place(of: 50, in: page))
        #expect(abs(after - before) < 1, "line 50 moved from \(before) to \(after)")
    }

    /// The strip is one line whatever the title: a 2,000 character title, an empty one and none take the same room.
    @Test func auditTheStripTakesOneHeightForAnyTitle() throws {
        func strip(_ title: String?) throws -> (height: CGFloat, top: CGFloat) {
            let current = title.map {
                MeetingChapter(startMilliseconds: 0, endMilliseconds: 10_000, title: $0, source: .firstWords)
            }
            let alone = NSHostingView(rootView: MeetingChapterTitleStrip(chapter: current).frame(width: 800))
            let page = try Page(
                Self.call(20), tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: current))
            defer { page.window.close() }
            page.host.layoutSubtreeIfNeeded()
            return (alone.fittingSize.height, try #require(Self.place(of: 0, in: page)))
        }
        let none = try strip(nil)
        #expect(none.height == MeetingChapterTitleStrip.height)
        #expect(try strip(String(repeating: "Cameron and Jon talked about the budget ", count: 50)) == none)
        #expect(try strip("") == none)
        #expect(try strip("Thermal") == none)
        #expect(try strip("\u{2800}") == none)
    }

    /// A seek storm across chapter boundaries, the strip's title changing with every seek: the reader keeps following
    /// and lands on the line of the last seek. With and without Reduce Motion.
    @Test(arguments: [false, true]) func auditASeekStormAcrossChaptersFollowsTheLastSeek(_ reduceMotion: Bool)
        async throws
    {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let segments = Self.call(300)
        let strip = { (index: Int) in
            MeetingChapterStrip(
                hasChapters: true,
                current: MeetingChapter(
                    startMilliseconds: index * 40_000, endMilliseconds: index * 40_000 + 40_000,
                    title: "Chapter \(index)", source: index % 2 == 0 ? .topic : .firstWords))
        }
        let page = try Page(segments, tab: .transcript, chapters: strip(0))
        defer { page.window.close() }
        try #require(try await page.settles { page.shows(0) })
        var generator = SystemRandomNumberGenerator()
        var seeks = 1
        var target = 0
        for _ in 0..<40 {
            target = Int.random(in: 0..<290, using: &generator)
            page.seek(to: Double(target) * 4 + 0.5, seeks)
            seeks += 1
            page.host.rootView = Page.view(
                segments, reader: page.reader, tab: .transcript, chapters: strip(target / 10))
            page.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(page.reader.isFollowing)
        let landed = target
        #expect(try await page.settles { page.shows(landed) || page.shows(landed + 1) }, "line \(landed)")
        #expect(page.reader.isFollowing)
    }

    // MARK: Who moves the page

    /// VoiceOver's cursor, a selection dragged past the edge and the keys announce no live scroll.
    @Test(arguments: ["VoiceOver", "drag", "key"], [true, false])
    func aMoveTheReaderDidNotAskForIsThePersons(_ way: String, _ reduceMotion: Bool) async throws {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let page = try Page(Self.call(300))
        defer { page.window.close() }
        page.seek(to: 200.5, 1)
        try #require(try await page.settles { page.shows(50) })
        // Past the reader's own scroll and the layouts after it, also on a busy Mac: with the audio held, the page holds
        // still for a while.
        try await page.play(for: 0.6)
        var still = 0
        var last = page.y
        try #require(
            try await Self.settle(page.host) {
                still = abs(page.y - last) < 1 ? still + 1 : 0
                last = page.y
                return still >= 40
            })
        #expect(page.reader.isFollowing)
        let before = page.y
        switch way {
        case "VoiceOver":
            try Self.assisted(page.host) { elements in
                let line = try #require(
                    elements.last { (Self.value($0, "accessibilityLabel") as? String)?.contains("Segment") == true })
                line.perform(NSSelectorFromString("accessibilityPerformAction:"), with: "AXScrollToVisible")
            }
        case "drag":
            page.scroll.contentView.scroll(to: NSPoint(x: 0, y: before + 500))
        default:
            let line = try #require(page.texts.first { $0.string.hasPrefix("Segment 50 ") })
            page.window.makeFirstResponder(line)
            page.window.press(121, NSPageDownFunctionKey)
        }
        #expect(try await Self.settle(page.host) { page.y > before + 50 })
        #expect(!page.reader.isFollowing && page.reader.canJump)
        let moved = page.y
        try await page.play(for: 1.2)
        #expect(page.y == moved)
        page.reader.jumpToPlaying()
        #expect(try await page.settles { page.shows(50) || page.shows(51) })
        #expect(page.reader.isFollowing)
    }

    /// Another size, or a line above that gets more words or fewer, moves the page without the person, with the
    /// player's room below the page or without it.
    @Test(arguments: [90, 0] as [CGFloat]) func aLayoutIsNotThePerson(_ inset: CGFloat) async throws {
        PlayerMotion.override = false
        defer { PlayerMotion.override = nil }
        var segments = Self.call(300)
        let page = try Page(segments, inset: inset)
        defer { page.window.close() }
        page.seek(to: 200.5, 1)
        #expect(try await page.settles { page.shows(50) })
        try await page.play(for: 0.6)
        for size in [NSSize(width: 480, height: 600), NSSize(width: 900, height: 600), NSSize(width: 900, height: 420)]
        {
            page.window.setContentSize(size)
            try await page.play(for: 0.8)
            #expect(page.reader.isFollowing, "\(size)")
        }
        page.window.setContentSize(NSSize(width: 800, height: 600))
        try await page.play(for: 0.8)
        for index in 44...52 {
            segments[index].text += String(repeating: "and it goes on for longer ", count: 12)
            page.host.rootView = Page.view(segments, reader: page.reader, inset: inset)
            try await page.play(for: 0.3)
            #expect(page.reader.isFollowing, "line \(index)")
        }
        let playing = Int(page.seconds) / 4
        #expect(try await page.settles { page.shows(playing) })
        // And back, which makes the page shorter.
        page.host.rootView = Page.view(Self.call(300), reader: page.reader, inset: inset)
        try await page.play(for: 0.8)
        #expect(page.reader.isFollowing)
    }

    /// The person's wheel, scroller and Page Down are theirs also in the grace after a layout, here the one that lines
    /// above the page getting fewer words start.
    @Test(arguments: ["wheel", "scroller", "Page Down"])
    func thePersonsMoveInALayoutsGraceIsTheirs(_ way: String) async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        var longer = Self.call(300)
        for index in 30...49 { longer[index].text += String(repeating: "and it goes on for longer ", count: 12) }
        let page = try Page(longer)
        defer { page.window.close() }
        page.seek(to: 200.5, 1)
        #expect(try await page.settles { page.shows(50) })
        try await page.play(for: 0.6)
        let line = try #require(page.texts.first { $0.string.hasPrefix("Segment 50 ") })
        if way == "Page Down" { #expect(page.window.makeFirstResponder(line)) }
        try #require(try await Self.settle(page.host) { !page.reader.isHoldingForLayout })
        try #require(page.reader.isFollowing)
        page.host.rootView = Page.view(Self.call(300), reader: page.reader)
        page.host.layoutSubtreeIfNeeded()
        try #require(page.reader.isHoldingForLayout)
        let before = page.y
        switch way {
        case "wheel":
            let wheel = try #require(
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0))
            page.scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        case "scroller":
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: page.scroll)
            page.scroll.contentView.scroll(to: NSPoint(x: 0, y: before - 120))
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: page.scroll)
        default:
            page.window.press(121, NSPageDownFunctionKey)
        }
        #expect(page.reader.isHoldingForLayout, "still in the grace")
        #expect(try await Self.settle(page.host) { !page.reader.isFollowing })
        let at = page.y
        try await page.play(for: 0.8)
        #expect(abs(page.y - at) < 300, "the page stays where the person put it")
    }

    /// A busy Mac can hold the layouts after another size back past the grace's 100 ms. They still move the page
    /// without the person, and a move after a layout pass in which the page held still is the person's again.
    @Test func aLayoutHeldBackByAStallIsNotThePerson() async throws {
        /// Moves the page in the next layout passes, as SwiftUI does while it measures the lines again.
        final class Layouts: NSView {
            var clip: NSClipView?
            var passes = 0
            override func layout() {
                super.layout()
                guard passes > 0, let clip else { return }
                passes -= 1
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + 20))
                DispatchQueue.main.async { self.needsLayout = true }
            }
        }
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let page = try Page(Self.call(300))
        defer { page.window.close() }
        page.seek(to: 200.5, 1)
        #expect(try await page.settles { page.shows(50) })
        try await page.play(for: 0.6)
        let layouts = Layouts(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        layouts.clip = page.scroll.contentView
        try #require(page.window.contentView?.superview).addSubview(layouts)
        // Only the height, so no line wraps again: the content keeps its height and starts no grace of its own.
        page.window.setContentSize(NSSize(width: 800, height: 500))
        // Within the grace, once the new size is laid out.
        try await page.play(for: 0.04)
        layouts.passes = 2
        layouts.needsLayout = true
        // The main thread is held well past 100 ms before the layouts come.
        usleep(300_000)
        #expect(try await Self.settle(page.host) { layouts.passes == 0 })
        try await page.play(for: 0.5)
        #expect(page.reader.isFollowing)
        // Then a move nobody asked for is the person's.
        let clip = page.scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - 200))
        #expect(!page.reader.isFollowing)
    }

    /// At the end of the call the page cannot go lower, and a wider window or fewer words take it up.
    @Test func aPageAtItsEndGoesOnFollowing() async throws {
        let page = try Page(Self.call(300))
        defer { page.window.close() }
        page.seek(to: 1_197.5, 1)
        #expect(try await page.settles { page.shows(299) })
        page.window.setContentSize(NSSize(width: 1_100, height: 900))
        try await page.play(for: 0.8)
        #expect(page.reader.isFollowing && page.y > 0)
        // Words taken out near the end make the page shorter at the same size.
        let before = page.y
        var segments = Self.call(300)
        for index in 285..<299 { segments[index].text = "Segment \(index) " }
        page.host.rootView = Page.view(segments, reader: page.reader)
        try await page.play(for: 0.5)
        #expect(page.reader.isFollowing && page.y < before)
    }

    @Test func nothingFollowsWhileTheMouseIsDown() async throws {
        var isDown = true
        let page = try Page(Self.call(300), mouseIsDown: { isDown })
        defer { page.window.close() }
        page.seek(to: 200.5, 1)
        try await page.play(for: 0.7)
        #expect(page.y == 0 && page.reader.target == nil)
        isDown = false
        #expect(try await page.settles { page.shows(50) })
    }

    /// A line already built is reached in one step with Reduce Motion and in many without.
    @Test(arguments: [true, false]) func theScrollIsAnimatedOnlyWithoutReduceMotion(_ reduceMotion: Bool) async throws {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let page = try Page(Self.call(300))
        defer { page.window.close() }
        page.seek(to: 200.5, 1)
        #expect(try await page.settles { page.shows(50) })
        try await page.play(for: 0.7)
        let places = Places(page.scroll.contentView)
        // Hidden behind the player, and built.
        let hidden = try #require(
            page.texts.filter { !$0.isHiddenOrHasHiddenAncestor }
                .map { (Int($0.string.split(separator: " ")[1])!, $0.convert($0.bounds, to: page.scroll).maxY) }
                .filter { $0.1 > page.bottom + 2 }.map(\.0).min())
        page.seek(to: Double(hidden * 4) + 0.5, 2)
        #expect(try await page.settles { page.shows(hidden) })
        try await page.play(for: 0.4)
        #expect(reduceMotion ? places.ys.count == 1 : places.ys.count > 2, "\(places.ys)")
        #expect(page.reader.isFollowing)
    }

    /// One tick of a wheel, or any other move, in the middle of the page's own scroll ends it: the page stays there.
    @Test(arguments: ["wheel", "VoiceOver"]) func aMoveEndsThePagesOwnScroll(_ way: String) async throws {
        PlayerMotion.override = false
        defer { PlayerMotion.override = nil }
        let page = try Page(Self.call(300))
        defer { page.window.close() }
        page.seek(to: 200.5, 1)
        #expect(try await page.settles { page.shows(50) })
        var start = page.y
        var hidden = 0
        // A busy Mac can finish the scroll before this gets its turn: then the next line's scroll is the one to stop.
        for seek in 2..<12 {
            try await page.play(for: 0.7)
            start = page.y
            let places = Places(page.scroll.contentView)
            hidden = try #require(
                page.texts.filter { !$0.isHiddenOrHasHiddenAncestor }
                    .map { (Int($0.string.split(separator: " ")[1])!, $0.convert($0.bounds, to: page.scroll).maxY) }
                    .filter { $0.1 > page.bottom + 2 }.map(\.0).min())
            page.seek(to: Double(hidden * 4) + 0.5, seek)
            #expect(try await page.settles { places.ys.count > 1 })
            if !page.shows(hidden) { break }
        }
        try #require(!page.shows(hidden))
        let at = page.y
        if way == "wheel" {
            let wheel = try #require(
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0))
            page.scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        } else {
            page.scroll.contentView.scroll(to: NSPoint(x: 0, y: at - 30))
        }
        #expect(!page.reader.isFollowing)
        try await page.play(for: 0.6)
        #expect(at > start && !page.shows(hidden) && abs(page.y - at) <= 40, "\(start) \(at) \(page.y)")
    }

    /// A citation clicked on the Summary tab plays and shows its line: the page goes there once.
    @Test func aCitationMovesThePageOnce() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let segments = Self.call(300)
        let summary = MeetingSummaryViewState(
            content: .init(
                overview: [
                    .init(
                        id: "o", text: "They agreed on the plan.",
                        anchors: [.init(id: "x", segmentIDs: ["s20"], startMilliseconds: 80_000, quote: "Segment 20")])
                ], decisions: [], actions: [], topics: [], hallmark: "on this Mac"))
        let page = try Page(segments, summary: summary, tab: .summary)
        defer { page.window.close() }
        // Nothing follows on this tab.
        page.seek(to: 600.5, 1)
        try await page.play(for: 0.7)
        #expect(!page.reader.showsTranscript && page.reader.target == nil)
        var actions = MeetingViewActions()
        actions.summary = { action in
            MainActor.assumeIsolated {
                if case .play = action { page.seek(to: 80.5, 2) }
            }
        }
        page.host.rootView = AnyView(
            MeetingView(
                state: Self.state(segments), actions: actions, summary: summary, tab: .summary, replay: page.reader))
        try Self.assisted(page.host) { elements in
            let anchor = try #require(
                elements.first {
                    (Self.value($0, "accessibilityLabel") as? String)?.hasPrefix("Play from 1:20") == true
                })
            anchor.perform(NSSelectorFromString("accessibilityPerformPress"))
        }
        #expect(page.seconds == 80.5)
        #expect(try await page.settles { page.shows(20) })
        let at = page.y
        try await page.play(for: 0.8)
        #expect(page.reader.target == nil && page.y == at)
    }

    /// The page's own jump to a far line is not the person's, also when a busy Mac makes it late. A jump that never
    /// reaches its line does not take the person's moves for its own.
    @Test(arguments: [0.1, 0.6, 1.5]) func aLateJumpIsNotThePersons(_ late: Double) async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let segments = Self.call(300)
        let reader = MeetingReplayReader(now: { clock.now }, mouseIsDown: { false })
        reader.setLines(segments.map { Self.line($0.id, $0.startMilliseconds, $0.endMilliseconds) })
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        let (window, host) = Self.host(Page.view(segments, reader: reader))
        defer { window.close() }
        let scroll = try #require(Self.all(NSScrollView.self, in: host).first)
        let clip = scroll.contentView
        for _ in 0..<40 {
            clock.now += 0.02
            reader.advance(to: 0.5)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        let before = clip.bounds.minY
        reader.advance(to: 800.5)
        // The page gets to it later, with no frame between.
        clock.now += late
        #expect(try await Self.settle(host) { clip.bounds.minY > before + 1_000 })
        #expect(reader.isFollowing && !reader.canJump)
        // Once a frame has found the line in view, the next move is the person's. SwiftUI's jump goes where it guesses
        // the rows above add up to, so the line can be built and still stand outside the page for a scroll or two.
        #expect(
            try await Self.settle(host) {
                clock.now += 0.02
                reader.advance(to: 800.5)
                return Self.shows(200, in: scroll)
            })
        clock.now += 1
        reader.advance(to: 800.5)
        // The lines built there are measured over the next layouts, and a move with them is theirs.
        #expect(try await Self.settle(host) { !reader.isHoldingForLayout })
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 300))
        #expect(!reader.isFollowing)
    }

    /// A seek over thousands of lines arrives, and the page keeps no view for each line it passed.
    @Test func aFarSeekArrivesAndLongFollowingKeepsFewRows() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let page = try Page(Self.call(3_000))
        defer { page.window.close() }
        page.seek(to: 11_000.5, 1)
        #expect(try await page.settles { page.shows(2_750) })
        #expect(page.reader.isFollowing)
        page.seek(to: 400.5, 2)
        #expect(try await page.settles { page.shows(100) })
        var most = 0
        for line in 101...400 {
            page.seconds = Double(line * 4) + 0.5
            page.reader.jumpToPlaying()
            page.reader.advance(to: page.seconds)
            page.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
            most = max(most, page.texts.count)
        }
        #expect(try await page.settles { page.shows(400) })
        #expect(most < 150, "\(most) views")
    }

    /// The page goes to a cited line itself, once, and following waits for that.
    @Test func aCitationHoldsFollowingAndIsShownOnce() async throws {
        let page = try Page(
            Self.call(300), cited: "s150", summary: MeetingSummaryViewState(), tab: .transcript)
        defer { page.window.close() }
        #expect(try await page.settles { page.shows(150) })
        #expect(page.reader.isFollowing)
        // The call plays at its start, so the page goes there afterwards.
        #expect(try await page.settles { page.shows(0) })
        let tabs = try #require(Self.all(NSSegmentedControl.self, in: page.host).first)
        for index in [0, 1] {
            tabs.selectedSegment = index
            tabs.sendAction(tabs.action, to: tabs.target)
            try await page.play(for: 0.3)
            #expect(page.reader.showsTranscript == (index == 1))
        }
        #expect(!page.shows(150) && page.y < 200)
        #expect(page.reader.isFollowing)
    }

    // MARK: Keys

    /// A key is the person's also while the page's own jump has not landed, in the page and in a line.
    @Test(arguments: ["page", "line"]) func aKeyDuringAJumpIsThePersons(_ place: String) async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let page = try Page(Self.call(300))
        defer { page.window.close() }
        page.seek(to: 200.5, 1)
        #expect(try await page.settles { page.shows(50) })
        try await page.play(for: 0.6)
        if place == "line" {
            let line = try #require(page.texts.first { $0.string.hasPrefix("Segment 50 ") })
            #expect(page.window.makeFirstResponder(line))
        } else {
            // Beside the words, clear of a scroll bar that is always shown.
            try page.window.click(NSPoint(x: 770, y: 300))
            #expect(page.focusIsOnThePage)
        }
        #expect(page.reader.isFollowing)
        // As a citation does: the page is on its way to a line.
        page.reader.holdTarget()
        let before = page.y
        // The page's Page Down is a live scroll anyway; its arrows move the page themselves.
        if place == "line" {
            page.window.press(121, NSPageDownFunctionKey)
        } else {
            page.window.press(125, NSDownArrowFunctionKey)
        }
        #expect(try await Self.settle(page.host) { page.y > before + 20 })
        #expect(!page.reader.isFollowing)
    }

    /// A focused line that scrolls away leaves its keys with the page.
    @Test func theKeysWorkAfterTheFocusedLineHasGone() async throws {
        let page = try Page(Self.call(300))
        defer { page.window.close() }
        #expect(try await page.settles { !page.texts.isEmpty })
        let line = try #require(page.texts.first { $0.string.hasPrefix("Segment 1 ") })
        page.window.makeFirstResponder(line)
        page.window.space()
        #expect(page.toggles == 1)
        page.seek(to: 600.5, 1)
        #expect(try await page.settles { page.shows(150) })
        #expect(try await Self.settle(page.host) { page.focusIsOnThePage })
        page.window.space()
        #expect(page.toggles == 2)
        try await page.play(for: 0.6)
        let before = page.y
        page.window.press(121, NSPageDownFunctionKey)
        #expect(try await Self.settle(page.host) { page.y > before + 300 })
        #expect(!page.reader.isFollowing)
        page.window.press(115, NSHomeFunctionKey)
        #expect(try await Self.settle(page.host) { page.y == 0 })
        for modifier in [NSEvent.ModifierFlags.command, .option, .control] {
            page.window.press(125, NSDownArrowFunctionKey, modifier)
        }
        page.window.press(125, NSDownArrowFunctionKey)
        #expect(try await Self.settle(page.host) { page.y > 0 })
        try await page.play(for: 0.1)
        #expect(page.y == 40)
    }

    /// Rename a call, then click beside the words or in the empty space under a short transcript: the name is kept and
    /// Space plays. The click is left of the scroll bar, which a Mac without a trackpad shows beside a long page.
    @Test(arguments: [3, 60], [NSPoint(x: 770, y: 300), NSPoint(x: 770, y: 110)])
    func aClickBesideTheWordsEndsAnEditOfTheTitle(_ lines: Int, _ point: NSPoint) async throws {
        let segments = Self.call(lines)
        let page = try Page(segments)
        defer { page.window.close() }
        var renamed: [String] = []
        page.host.rootView = AnyView(
            MeetingView(
                state: Self.state(segments), actions: MeetingViewActions(rename: { renamed.append($0) }),
                replay: page.reader
            )
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 90) })
        var field: NSTextField?
        #expect(
            try await Self.settle(page.host) {
                field = Self.all(NSTextField.self, in: page.host).first { $0.stringValue == "Weekly sync" }
                return field != nil
            })
        page.scroll.scrollerStyle = .legacy
        try await page.play(for: 0.2)
        let title = try #require(field)
        #expect(page.window.makeFirstResponder(title))
        let editor = try #require(title.currentEditor() as? NSTextView)
        editor.insertText("Monday call", replacementRange: NSRange(location: 0, length: 11))
        try await page.play(for: 0.1)
        try page.window.click(point)
        #expect(try await Self.settle(page.host) { title.currentEditor() == nil })
        #expect(renamed == ["Monday call"])
        page.window.space()
        #expect(page.toggles == 1)
    }

    /// A control in the player that has the focus gets its own Space. No real button can show it here: SwiftUI's take the
    /// focus only with the Mac's own Keyboard navigation setting, and AppKit's answer no key in a window off screen.
    @Test func spaceGoesToTheFocusedControl() async throws {
        final class Control: NSView {
            var keys = ""
            override var acceptsFirstResponder: Bool { true }
            override func keyDown(with event: NSEvent) { keys += event.characters ?? "" }
        }
        struct Beside: NSViewRepresentable {
            let control: Control
            func makeNSView(context: Context) -> Control { control }
            func updateNSView(_ view: Control, context: Context) {}
        }
        let segments = Self.call(3)
        let page = try Page(segments)
        defer { page.window.close() }
        let control = Control()
        page.host.rootView = AnyView(
            MeetingView(state: Self.state(segments), actions: MeetingViewActions(), replay: page.reader)
                .safeAreaInset(edge: .bottom, spacing: 0) { Beside(control: control).frame(height: 90) })
        #expect(try await Self.settle(page.host) { control.window === page.window })
        try await page.play(for: 0.2)
        try page.window.click(NSPoint(x: 790, y: 300))
        page.window.space()
        #expect(page.toggles == 1 && control.keys.isEmpty)
        #expect(page.window.makeFirstResponder(control))
        page.window.space()
        #expect(page.toggles == 1 && control.keys == " ")
    }

    /// The line actions button beside a line shows itself while it has the focus, as under the pointer, so Tab finds it;
    /// with memory's Remember Line… in it and with Redact… alone.
    @Test(arguments: [false, true], [false, true])
    func aFocusedLineActionsButtonShows(_ replays: Bool, _ remembers: Bool) async throws {
        let segments = Self.segments(["One", "Two", "Three"])
        var actions = MeetingViewActions()
        if remembers { actions.remember = { _, _ in } }
        let host = NSHostingView(
            rootView: MeetingView(
                state: Self.state(segments), actions: actions, replay: replays ? Self.reader(segments) : nil))
        let window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        func image() async throws -> NSBitmapImageRep {
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return image
        }
        /// Where two pictures differ, in points.
        func changed(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> NSRect? {
            let (pa, pb) = (try #require(a.bitmapData), try #require(b.bitmapData))
            var box: NSRect?
            for y in 0..<a.pixelsHigh where memcmp(pa + y * a.bytesPerRow, pb + y * a.bytesPerRow, a.bytesPerRow) != 0 {
                for x in 0..<a.pixelsWide {
                    let at = y * a.bytesPerRow + x * a.bitsPerPixel / 8
                    guard (0..<3).contains(where: { abs(Int(pa[at + $0]) - Int(pb[at + $0])) > 12 }) else { continue }
                    let point = NSRect(x: x, y: y, width: 1, height: 1)
                    box = box?.union(point) ?? point
                }
            }
            let scale = CGFloat(a.pixelsWide) / host.bounds.width
            return box.map {
                NSRect(x: $0.minX / scale, y: $0.minY / scale, width: $0.width / scale, height: $0.height / scale)
            }
        }
        let rest = try await image()
        var shown: [NSRect] = []
        for proxy in Self.all(NSView.self, in: host) where String(describing: type(of: proxy)) == "KeyViewProxy" {
            #expect(window.makeFirstResponder(proxy))
            if let box = try changed(rest, try await image()) { shown.append(box) }
        }
        // One small mark at the end of each line, and nothing else on the page changes with the focus.
        #expect(shown.count == segments.count)
        #expect(shown.allSatisfy { $0.width < 24 && $0.height < 24 && $0.minX > host.bounds.width * 0.75 })
        #expect(Set(shown.map { Int($0.minY / 10) }).count == segments.count)
    }

    @Test func aSpaceTypedInTheTitleOrASummaryLineIsTyped() async throws {
        let summary = MeetingSummaryViewState(
            content: .init(
                overview: [.init(id: "1", text: "We ship Monday", anchors: [])], decisions: [], actions: [],
                topics: [], hallmark: "on this Mac"))
        let page = try Page(Self.call(3), summary: summary, tab: .summary)
        defer { page.window.close() }
        for text in ["Weekly sync", "We ship Monday"] {
            var field: NSTextField?
            #expect(
                try await Self.settle(page.host) {
                    field = Self.all(NSTextField.self, in: page.host).first { $0.stringValue == text }
                    return field != nil
                })
            #expect(page.window.makeFirstResponder(field))
            field?.currentEditor()?.selectedRange = NSRange(location: 2, length: 0)
            page.window.space()
            #expect(try await Self.settle(page.host) { field?.currentEditor()?.string.count == text.count + 1 })
        }
        #expect(page.toggles == 0)
    }

    /// Selected words go when another line takes the focus.
    @Test func onlyOneLineHasASelection() async throws {
        let page = try Page(Self.call(5))
        defer { page.window.close() }
        #expect(try await page.settles { page.texts.count == 5 })
        let lines = page.texts
        page.window.makeFirstResponder(lines[0])
        lines[0].setSelectedRange(NSRange(location: 0, length: 4))
        page.window.makeFirstResponder(lines[1])
        #expect(lines[0].selectedRange().length == 0)
    }

    // MARK: The rows

    /// The final pass can write a line past the recording's end: it has a plain time and nothing to play.
    @Test func aLinePastTheAudioCannotBePlayed() async throws {
        let page = try Page(Self.call(2), reached: 1)
        defer { page.window.close() }
        let actions = Self.assisted(page.host) { elements in
            elements.filter { (Self.value($0, "accessibilityLabel") as? String)?.contains("Segment") == true }
                .map { Self.value($0, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? [] }
        }
        #expect(actions.map { line in line.contains { $0.name == "Play from Here" } } == [true, false])
    }

    /// Ink against `ink-2` is a small step, so Increase Contrast adds a rule beside the spoken lines.
    @Test func increaseContrastMarksTheSpokenLines() {
        PlayerMotion.contrastOverride = true
        defer { PlayerMotion.contrastOverride = nil }
        let (reader, views) = Self.playing([Self.line("a", 100, 1_000), Self.line("b", 2_000, 3_000)])
        for (view, id) in zip(views, ["a", "b"]) {
            view.wantsLayer = true
            view.isLine = true
            view.resetHighlight()
            reader.register(view, lineID: id)
        }
        reader.advance(to: 0.5)
        #expect(views.map(\.spokenMark.isHidden) == [false, true])
        reader.update(isAvailable: true, isEngaged: false, isPlaying: false, rate: 1, seeks: 0)
        #expect(views.map(\.spokenMark.isHidden) == [true, true])
        PlayerMotion.contrastOverride = false
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        reader.advance(to: 0.5)
        #expect(views.map(\.spokenMark.isHidden) == [true, true])
    }
}

// MARK: - Audit round 2 attacks (run role)

extension MeetingReplayReaderTests {
    /// Records the place of a line at every move of the page or its content, so a jump for one frame shows.
    @MainActor private final class LineWatch: NSObject {
        private(set) var places: [CGFloat] = []
        private let measure: () -> CGFloat?
        private var tokens: [NSObjectProtocol] = []

        init(_ scroll: NSScrollView, _ measure: @escaping () -> CGFloat?) {
            self.measure = measure
            super.init()
            for (name, object) in [
                (NSView.boundsDidChangeNotification, scroll.contentView as NSView),
                (NSView.frameDidChangeNotification, scroll.documentView ?? scroll.contentView),
            ] {
                tokens.append(
                    NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) {
                        [weak self] _ in
                        MainActor.assumeIsolated { self?.sample() }
                    })
            }
        }

        func sample() { if let place = measure() { places.append(place) } }
        func stop() { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    private static let stripBottomSlack: CGFloat = 1
    /// Where the strip ends in the page's scroll view: the test window has no toolbar, so the strip lies at the top of
    /// the scroll view whatever the page does with its room, and the page's top margin is that room alone. A toolbar
    /// in this harness would stack the margin on its inset; the check stops the tests rather than let them weaken.
    private static func stripBottom(_ page: Page) throws -> CGFloat {
        let height = MeetingChapterTitleStrip.height
        try #require(
            abs(page.scroll.contentInsets.top - height) < 0.5,
            "the page's top margin is the strip's room alone: \(page.scroll.contentInsets.top)")
        return height
    }

    /// The room comes while the person reads with playback paused, mid-page: the line under the reader never moves,
    /// not even for one move of the page, with Reduce Motion on and off.
    @Test(arguments: [false, true]) func audit2RoomWhilePausedMovesNoLineAfterAnyLayout(_ reduceMotion: Bool)
        async throws
    {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 50, in: page))
        var places: [CGFloat] = []
        page.host.rootView = Page.view(
            segments, reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: nil), room: true)
        page.host.layoutSubtreeIfNeeded()
        let immediate = try #require(Self.place(of: 50, in: page))
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(10))
            page.host.layoutSubtreeIfNeeded()
            if let place = Self.place(of: 50, in: page) { places.append(place) }
        }
        #expect(abs(immediate - before) < 1, "after one layout line 50 moved from \(before) to \(immediate)")
        let worst = places.map { abs($0 - before) }.max() ?? 0
        #expect(worst < 1, "line 50 was \(worst) pt away after a layout: \(places)")
    }

    /// The room comes inside an animated transaction: the content's padding may animate while the page moved at once.
    @Test func audit2RoomInAnAnimatedUpdateMovesNoLine() async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 50, in: page))
        var places: [CGFloat] = []
        withAnimation(.easeInOut(duration: 0.4)) {
            page.host.rootView = Page.view(
                segments, reader: page.reader, tab: .transcript,
                chapters: MeetingChapterStrip(hasChapters: true, current: nil), room: true)
        }
        for _ in 0..<60 {
            page.host.layoutSubtreeIfNeeded()
            if let place = Self.place(of: 50, in: page) { places.append(place) }
            try await Task.sleep(for: .milliseconds(10))
        }
        let worst = places.map { abs($0 - before) }.max() ?? 0
        #expect(worst < 1, "line 50 was \(worst) pt away: \(places)")
    }

    /// The person reads the last lines (the page at its end) when the room comes: the last line stays.
    @Test func audit2RoomAtTheEndOfThePageMovesNoLine() async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(296))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        let clip = page.scroll.contentView
        for _ in 0..<8 {
            var bounds = clip.bounds
            bounds.origin.y = page.scroll.documentView?.frame.height ?? 0
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            page.scroll.reflectScrolledClipView(clip)
            _ = try await page.frames(10) { false }
        }
        try #require(try await Self.holdsStill(page))
        try #require(page.texts.contains { $0.string.hasPrefix("Segment 299 ") }, "the last line is built")
        let before = try #require(Self.place(of: 299, in: page))
        page.host.rootView = Page.view(
            segments, reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: nil), room: true)
        _ = try await page.frames(30) { false }
        let after = try #require(Self.place(of: 299, in: page))
        #expect(abs(after - before) < 1, "line 299 moved from \(before) to \(after)")
    }

    /// The room comes in the same update as new lines below (the final pass finished with more words at the end).
    @Test func audit2RoomWithNewLinesBelowMovesNoLine() async throws {
        let page = try Page(Self.call(280), tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 50, in: page))
        page.host.rootView = Page.view(
            Self.call(300), reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: nil), room: true)
        _ = try await page.frames(30) { false }
        let after = try #require(Self.place(of: 50, in: page))
        #expect(abs(after - before) < 1, "line 50 moved from \(before) to \(after)")
    }

    /// The strip lies over the top of the page. Seeking back line by line, the playing line climbs the page; the
    /// reader takes a line under the strip for one in view. Is the playing line ever under the strip?
    @Test func audit2ThePlayingLineIsNeverUnderTheStrip() async throws {
        let segments = Self.call(300)
        let page = try Page(
            segments, tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(60))
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let stripBottom = try Self.stripBottom(page)
        var hidden: [String] = []
        var seeks = 2
        for index in stride(from: 59, through: 20, by: -1) {
            page.seconds = Double(index) * 4 + 0.5
            page.reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: seeks)
            seeks += 1
            for _ in 0..<12 {
                page.tick(0.01)
                page.host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            if let top = Self.place(of: index, in: page), top < stripBottom - Self.stripBottomSlack {
                hidden.append("line \(index) at \(top)")
            }
        }
        #expect(hidden.isEmpty, "the playing line was under the strip (bottom \(stripBottom)): \(hidden)")
    }

    /// A line taller than the page is followed with its top at the top of the page, which the strip covers.
    @Test func audit2ATallPlayingLineStartsBelowTheStrip() async throws {
        var segments = Self.call(120)
        segments[50].text =
            "Segment 50 " + String(repeating: "a very long stretch of one speaker talking on ", count: 160)
        let page = try Page(
            segments, tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(49))
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        page.seconds = 50 * 4 + 0.5
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 2)
        for _ in 0..<40 {
            page.tick(0.001)
            page.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let line = try #require(page.texts.first { $0.string.hasPrefix("Segment 50 ") })
        let frame = line.convert(line.bounds, to: page.scroll)
        try #require(frame.height > page.bottom, "the line is taller than the page")
        let stripBottom = try Self.stripBottom(page)
        #expect(
            frame.minY >= stripBottom - 1, "the tall line starts at \(frame.minY), the strip ends at \(stripBottom)")
    }

    /// Page Down with the strip over the page: text that was below the page before is under the strip after, so the
    /// person never sees it.
    @Test func audit2PageDownSkipsNoTextUnderTheStrip() async throws {
        let page = try Page(
            Self.call(300), tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter))
        defer { page.window.close() }
        page.host.layoutSubtreeIfNeeded()
        let clip = page.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 4_000))
        page.scroll.reflectScrolledClipView(clip)
        page.host.layoutSubtreeIfNeeded()
        let shownBottom = page.y + page.bottom
        page.scroll.pageDown(nil)
        page.host.layoutSubtreeIfNeeded()
        let hiddenTop = page.y
        let hiddenBottom = try hiddenTop + Self.stripBottom(page)
        let skipped = hiddenBottom - max(shownBottom, hiddenTop)
        #expect(skipped <= 1, "\(skipped) pt of text was never shown: below the page, then under the strip")
    }

}

extension MeetingReplayReaderTests {
    /// Lines of random lengths, the person pressing Back 15 again and again while it plays: how much of the playing
    /// line does the strip cover, at worst?
    @Test func audit2BackFifteenNeverHidesThePlayingLineUnderTheStrip() async throws {
        var generator = SeededGenerator(seed: 7)
        let segments = Self.segments(
            (0..<200).map {
                "Segment \($0) "
                    + String(repeating: "word ", count: Int.random(in: 1...40, using: &generator))
            })
        let page = try Page(
            segments, tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(180))
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let stripBottom = try Self.stripBottom(page)
        var worst: (covered: CGFloat, line: Int) = (0, -1)
        var seeks = 2
        var seconds = page.seconds
        while seconds > 20 {
            seconds -= 15
            page.seconds = seconds
            page.reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: seeks)
            seeks += 1
            for _ in 0..<12 {
                page.tick(0.01)
                page.host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            let index = Int(page.seconds / 4)
            if let top = Self.place(of: index, in: page), top < stripBottom, top > -1 {
                let covered = stripBottom - top
                if covered > worst.covered { worst = (covered, index) }
            }
        }
        #expect(worst.covered < 1, "the strip covered the top \(worst.covered) pt of playing line \(worst.line)")
    }

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The page a little above its end (less than the room from it) when the room comes.
    @Test(arguments: [0, 10, 30, 60, 200]) func audit2RoomNearTheEndMovesNoLine(_ fromEnd: CGFloat) async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(296))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        let clip = page.scroll.contentView
        for _ in 0..<8 {
            var bounds = clip.bounds
            bounds.origin.y = page.scroll.documentView?.frame.height ?? 0
            let end = clip.constrainBoundsRect(bounds).origin
            clip.scroll(to: NSPoint(x: end.x, y: end.y - fromEnd))
            page.scroll.reflectScrolledClipView(clip)
            _ = try await page.frames(10) { false }
        }
        try #require(try await Self.holdsStill(page))
        let line = try #require(
            (280..<300).last { Self.place(of: $0, in: page).map { $0 > 100 && $0 < 400 } ?? false })
        let before = try #require(Self.place(of: line, in: page))
        let y = page.y
        page.host.rootView = Page.view(
            segments, reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: nil), room: true)
        page.host.layoutSubtreeIfNeeded()
        let immediate = Self.place(of: line, in: page) ?? -1
        _ = try await page.frames(30) { false }
        let after = try #require(Self.place(of: line, in: page))
        #expect(
            abs(after - before) < 1,
            "\(fromEnd) pt from the end: line \(line) moved from \(before) to \(after) (\(immediate) after one layout), page \(y) to \(page.y)"
        )
    }
}

extension MeetingReplayReaderTests {
    /// VoiceOver moves its cursor to a line above the page (reading back): AppKit scrolls the line to the top of the
    /// page, which the strip covers. Is the line VoiceOver reads under the strip?
    @Test func audit2VoiceOverReadingBackLandsBelowTheStrip() async throws {
        let page = try Page(
            Self.call(300), tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        try #require(try await Self.holdsStill(page))
        let stripBottom = try Self.stripBottom(page)
        // The first line whose top is above the page but that is built.
        let index = try #require((30..<50).last { (Self.place(of: $0, in: page) ?? 0) < -5 })
        try Self.assisted(page.host) { elements in
            let line = try #require(
                elements.first {
                    (Self.value($0, "accessibilityLabel") as? String)?.contains("Segment \(index) ") == true
                })
            line.perform(NSSelectorFromString("accessibilityPerformAction:"), with: "AXScrollToVisible")
        }
        _ = try await page.frames(20) { false }
        let top = try #require(Self.place(of: index, in: page))
        #expect(
            top >= stripBottom - 1,
            "VoiceOver's line \(index) starts at \(top), under the strip that ends at \(stripBottom)")
    }

    /// The page a few points from its top when the room comes: it is not at its top, so the line keeps its place.
    @Test(arguments: [2, 20, 39]) func audit2RoomJustBelowTheTopMovesNoLine(_ offset: CGFloat) async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        page.host.layoutSubtreeIfNeeded()
        let clip = page.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: -page.scroll.contentInsets.top + offset))
        page.scroll.reflectScrolledClipView(clip)
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 3, in: page))
        page.host.rootView = Page.view(
            segments, reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: nil), room: true)
        _ = try await page.frames(30) { false }
        let after = try #require(Self.place(of: 3, in: page))
        #expect(abs(after - before) < 1, "\(offset) pt below the top: line 3 moved from \(before) to \(after)")
    }
}

extension MeetingReplayReaderTests {
    /// The code auditor's probe (round 2): the playing line sits 6 pt from the top of the page, under the strip, when
    /// the person jumps to it or seeks to it. The strip covers the page's top margin, so the line is out of view, and
    /// the reader brings it out below the strip. Under Reduce Motion, so the reader's move lands at once: an animated
    /// move runs on the Mac's time while a driven page's clock runs up to ten times faster, and could outlast the
    /// reader's goal (the run audit's flake of round 3).
    @Test(arguments: ["jump", "seek"]) func thePlayingLineComesOutFromUnderTheStrip(_ how: String) async throws {
        let page = try Page(
            Self.call(300), tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        try #require(try await Self.holdsStill(page))
        let stripBottom = try Self.stripBottom(page)
        let clip = page.scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y += try #require(Self.place(of: 50, in: page)) - 6
        clip.scroll(to: bounds.origin)
        page.scroll.reflectScrolledClipView(clip)
        page.host.layoutSubtreeIfNeeded()
        let under = try #require(Self.place(of: 50, in: page))
        try #require(under < stripBottom - 20, "line 50 is under the strip, at \(under)")
        page.reader.userScrolled()
        if how == "jump" { page.reader.jumpToPlaying() } else { page.seek(to: page.seconds, 2) }
        #expect(
            try await page.frames(200) {
                page.tick(0.001)
                return (Self.place(of: 50, in: page) ?? 0) >= stripBottom - 1
            })
        #expect(try await page.frames(50) { page.reader.isAtRest })
        #expect(page.reader.isFollowing)
    }
}

// MARK: - Audit round 3 attacks (run role), adopted in the notes chore

extension MeetingReplayReaderTests {
    /// Gives a page the library window's chrome: the content runs under a unified toolbar, so the page's scroll view
    /// has a top safe area that the strip's margin stacks on.
    private static func withToolbar(_ page: Page) {
        page.window.styleMask.insert(.fullSizeContentView)
        page.window.toolbar = NSToolbar(identifier: "audit3")
        page.window.toolbarStyle = .unified
        page.host.layoutSubtreeIfNeeded()
    }

    /// The chapter title's frame in the page's scroll view, from its accessibility element.
    private static func titleFrame(_ page: Page) -> NSRect? {
        let screen: NSRect? = assisted(page.host) { elements in
            elements.lazy.compactMap { element -> NSRect? in
                guard (value(element, "accessibilityLabel") as? String) == "Thermal",
                    let element = element as? NSAccessibilityElementProtocol
                else { return nil }
                return element.accessibilityFrame()
            }.first
        }
        guard let screen else { return nil }
        return page.scroll.convert(page.window.convertFromScreen(screen), from: nil)
    }

    private static func roomArrives(_ page: Page, _ segments: [MeetingSegmentInput], cited: String? = nil) {
        page.host.rootView = Page.view(
            segments, reader: page.reader, cited: cited, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter), room: true)
    }

    /// Under a toolbar the room is a margin below the toolbar's inset, and the strip lies exactly over it.
    @Test func audit3TheMarginStacksUnderTheToolbar() throws {
        func measure(_ room: Bool) throws -> (inset: CGFloat, safe: CGFloat, line: CGFloat, title: NSRect?) {
            let page = try Page(
                Self.call(30), tab: .transcript,
                chapters: room ? MeetingChapterStrip(hasChapters: true, current: Self.chapter) : nil, room: room)
            defer { page.window.close() }
            Self.withToolbar(page)
            return (
                page.scroll.contentInsets.top, page.host.safeAreaInsets.top, try #require(Self.place(of: 0, in: page)),
                Self.titleFrame(page)
            )
        }
        let without = try measure(false)
        let with = try measure(true)
        #expect(without.safe > 20, "the toolbar gives a top safe area: \(without.safe)")
        #expect(abs(without.inset - without.safe) < 1, "inset \(without.inset), safe \(without.safe)")
        #expect(abs(with.inset - with.safe - 34) < 1, "inset \(with.inset), safe \(with.safe)")
        #expect(abs(with.line - without.line - 34) < 1, "line 0 at \(with.line), without the room \(without.line)")
        let title = try #require(with.title, "the title is drawn")
        #expect(title.minY >= with.safe - 1, "title \(title) under the toolbar, which ends at \(with.safe)")
        #expect(title.maxY <= with.safe + 34 + 1, "title \(title) below the strip, which ends at \(with.safe + 34)")
    }

    /// Under a toolbar, seeking back line by line: the playing line never stops under the strip or the toolbar.
    @Test func audit3UnderAToolbarThePlayingLineIsNeverUnderTheStrip() async throws {
        let page = try Page(
            Self.call(300), tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        Self.withToolbar(page)
        try #require(try await page.reach(60))
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let stripBottom = page.scroll.contentInsets.top
        try #require(stripBottom > 60)
        var hidden: [String] = []
        var seeks = 2
        for index in stride(from: 59, through: 20, by: -1) {
            page.seconds = Double(index) * 4 + 0.5
            page.reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: seeks)
            seeks += 1
            for _ in 0..<12 {
                page.tick(0.01)
                page.host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            if let top = Self.place(of: index, in: page), top < stripBottom - 1 {
                hidden.append("line \(index) at \(top)")
            }
        }
        #expect(hidden.isEmpty, "the playing line was under the strip (bottom \(stripBottom)): \(hidden)")
    }

    /// Under a toolbar, VoiceOver reading back scrolls a line above the page into view: below the strip.
    @Test func audit3UnderAToolbarVoiceOverReadingBackLandsBelowTheStrip() async throws {
        let page = try Page(
            Self.call(300), tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        Self.withToolbar(page)
        try #require(try await page.reach(50))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        try #require(try await Self.holdsStill(page))
        let stripBottom = page.scroll.contentInsets.top
        let index = try #require((30..<50).last { (Self.place(of: $0, in: page) ?? 0) < stripBottom - 40 })
        try Self.assisted(page.host) { elements in
            let line = try #require(
                elements.first {
                    (Self.value($0, "accessibilityLabel") as? String)?.contains("Segment \(index) ") == true
                })
            line.perform(NSSelectorFromString("accessibilityPerformAction:"), with: "AXScrollToVisible")
        }
        _ = try await page.frames(20) { false }
        let top = try #require(Self.place(of: index, in: page))
        #expect(top >= stripBottom - 1, "VoiceOver's line \(index) starts at \(top), the strip ends at \(stripBottom)")
    }

    /// Under a toolbar, Page Down: nothing below the page before is under the strip or the toolbar after.
    @Test func audit3UnderAToolbarPageDownSkipsNoText() async throws {
        let page = try Page(
            Self.call(300), tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter))
        defer { page.window.close() }
        Self.withToolbar(page)
        let clip = page.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 4_000))
        page.scroll.reflectScrolledClipView(clip)
        page.host.layoutSubtreeIfNeeded()
        let shownBottom = page.y + page.bottom - clip.frame.minY
        page.scroll.pageDown(nil)
        page.host.layoutSubtreeIfNeeded()
        let shownTop = page.y + page.scroll.contentInsets.top - clip.frame.minY
        #expect(shownTop <= shownBottom + 1, "\(shownTop - shownBottom) pt never shown (clip at \(clip.frame.minY))")
    }

    enum Where: String, CaseIterable, Sendable { case mid, end, nearEnd, nearTop, top }

    /// Under a toolbar, the room comes at the end of the final pass with the page in each place, Reduce Motion on and
    /// off: no line moves, and a page at its top goes to its new top.
    @Test(arguments: Where.allCases, [false, true]) func audit3UnderAToolbarTheRoomMovesNoLine(
        _ place: Where, _ reduceMotion: Bool
    ) async throws {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        Self.withToolbar(page)
        let clip = page.scroll.contentView
        func go(_ y: (CGFloat, CGFloat) -> CGFloat) async throws {
            for _ in 0..<8 {
                var bounds = clip.bounds
                bounds.origin.y = page.scroll.documentView?.frame.height ?? 0
                let end = clip.constrainBoundsRect(bounds).origin.y
                clip.scroll(to: NSPoint(x: 0, y: y(-page.scroll.contentInsets.top, end)))
                page.scroll.reflectScrolledClipView(clip)
                _ = try await page.frames(10) { false }
            }
        }
        switch place {
        case .mid: try #require(try await page.reach(50))
        case .end, .nearEnd: try #require(try await page.reach(296))
        case .nearTop, .top: break
        }
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        switch place {
        case .mid: break
        case .end: try await go { _, end in end }
        case .nearEnd: try await go { _, end in end - 12 }
        case .nearTop: try await go { top, _ in top + 20 }
        case .top: try await go { top, _ in top }
        }
        try #require(try await Self.holdsStill(page))
        let line = try #require(
            (0..<300).first { Self.place(of: $0, in: page).map { $0 > 80 && $0 < 400 } ?? false })
        let before = try #require(Self.place(of: line, in: page))
        let y = page.y
        Self.roomArrives(page, segments)
        page.host.layoutSubtreeIfNeeded()
        let immediate = Self.place(of: line, in: page) ?? .nan
        _ = try await page.frames(30) { false }
        let after = try #require(Self.place(of: line, in: page))
        let expected = place == .top ? before + 34 : before
        #expect(
            abs(after - expected) < 1,
            "\(place): line \(line) went from \(before) to \(after) (\(immediate) after one layout), page \(y) to \(page.y)"
        )
        if place == .top {
            #expect(abs(page.y + page.scroll.contentInsets.top) < 1, "a page at its top goes to its new top: \(page.y)")
        }
    }

    /// The final pass finishes while the call plays at its last lines and the page follows (Reduce Motion on and off):
    /// the line keeps its place, following goes on, and the playing line stays in view below the strip.
    @Test(arguments: [false, true]) func audit3TheRoomAtTheEndWhileFollowing(_ reduceMotion: Bool) async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(297))
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        try #require(try await Self.holdsStill(page))
        try #require(page.reader.isFollowing)
        let before = try #require(Self.place(of: 297, in: page))
        Self.roomArrives(page, segments)
        page.host.layoutSubtreeIfNeeded()
        var worst: CGFloat = 0
        for _ in 0..<30 {
            page.tick(0.01)
            page.host.layoutSubtreeIfNeeded()
            if let place = Self.place(of: 297, in: page) { worst = max(worst, abs(place - before)) }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(worst < 1, "line 297 went \(worst) pt from \(before)")
        #expect(page.reader.isFollowing)
        let top = try #require(Self.place(of: 297, in: page))
        #expect(top >= page.scroll.contentInsets.top - 1)
    }

    /// After the latch, chapters come, go and come again while the call plays at its last lines and the page follows:
    /// nothing moves and following goes on.
    @Test func audit3ChaptersFlickerAtTheEndWhileFollowing() async throws {
        let segments = Self.call(300)
        let page = try Page(
            segments, tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter),
            driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(297))
        try #require(try await Self.holdsStill(page))
        let before = try #require(Self.place(of: 297, in: page))
        let y = page.y
        for strip in [
            nil, MeetingChapterStrip(hasChapters: false, current: nil),
            MeetingChapterStrip(hasChapters: true, current: Self.chapter), nil,
        ] {
            page.host.rootView = Page.view(
                segments, reader: page.reader, tab: .transcript, chapters: strip, room: false)
            for _ in 0..<5 {
                page.tick(0.01)
                page.host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            let after = try #require(Self.place(of: 297, in: page))
            #expect(abs(after - before) < 1, "chapters \(String(describing: strip)): line 297 went to \(after)")
            #expect(abs(page.y - y) < 1)
        }
        #expect(page.reader.isFollowing)
    }

    /// The person scrolls in the turn after the room came: the keeper let go at the end of the layout's turn (not at
    /// its one-second expiry, and its observer is gone), so the page goes where they put it.
    @Test func audit3AScrollAfterTheRoomIsKept() async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        try #require(try await Self.holdsStill(page))
        let y = page.y
        Self.roomArrives(page, segments)
        page.host.layoutSubtreeIfNeeded()
        try #require(abs(page.y - y) < 1)
        try await Task.sleep(for: .milliseconds(20))
        await Task.yield()
        let clip = page.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: y + 80))
        page.scroll.reflectScrolledClipView(clip)
        _ = try await page.frames(30) { false }
        #expect(abs(page.y - (y + 80)) < 1, "the person's scroll to \(y + 80) became \(page.y)")
    }

    /// The room comes while paused and following (the final pass ends on an open page), then the person plays and,
    /// once the playing line is in view, presses Page Down: that move is theirs and stops following.
    @Test func audit3PageDownAfterTheRoomAndPlayStopsFollowing() async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        try #require(try await Self.holdsStill(page))
        Self.roomArrives(page, segments)
        _ = try await page.frames(30) { false }
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 1)
        _ = try await page.frames(20) {
            page.tick(0.01)
            return false
        }
        try #require(page.reader.isFollowing)
        let line = try #require(page.texts.first { $0.string.hasPrefix("Segment 50 ") })
        page.window.makeFirstResponder(line)
        page.window.press(121, NSPageDownFunctionKey)
        page.host.layoutSubtreeIfNeeded()
        let moved = page.y
        try await page.play(for: 1.5)
        #expect(!page.reader.isFollowing)
        #expect(abs(page.y - moved) < 1, "the page went back from \(moved) to \(page.y)")
    }

    /// The room comes while the reader's own animated scroll to a far line is in flight.
    @Test func audit3TheRoomDuringTheReadersScroll() async throws {
        let segments = Self.call(300)
        let page = try Page(segments, tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(50))
        PlayerMotion.override = false
        defer { PlayerMotion.override = nil }
        try #require(try await Self.holdsStill(page))
        page.seconds = 56 * 4 + 0.5
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 2)
        for _ in 0..<3 {
            page.tick(0.01)
            page.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        Self.roomArrives(page, segments)
        #expect(
            try await page.frames(300) {
                page.tick(0.01)
                guard let top = Self.place(of: 56, in: page) else { return false }
                return top >= page.scroll.contentInsets.top - 1 && top < page.bottom
            })
        #expect(page.reader.isFollowing)
    }

    /// A page shorter than the window gets the room: it is at its top, and the header is below the strip.
    @Test func audit3AShortPageGoesBelowTheStrip() async throws {
        let segments = Self.call(4)
        let page = try Page(segments, tab: .transcript, room: false)
        defer { page.window.close() }
        page.host.layoutSubtreeIfNeeded()
        let before = try #require(Self.place(of: 0, in: page))
        Self.roomArrives(page, segments)
        page.host.layoutSubtreeIfNeeded()
        _ = try await page.frames(20) { false }
        let after = try #require(Self.place(of: 0, in: page))
        #expect(abs(after - before - 34) < 1, "line 0 from \(before) to \(after)")
        #expect(abs(page.y + page.scroll.contentInsets.top) < 1)
    }
}

extension MeetingReplayReaderTests {
    /// The final pass ends with new lines after the last one while the person reads at the page's end.
    @Test(arguments: [false, true]) func audit3TheRoomWithNewLinesAtTheEnd(_ reduceMotion: Bool) async throws {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let page = try Page(Self.call(280), tab: .transcript, room: false, driven: true)
        defer { page.window.close() }
        try #require(try await page.reach(276))
        page.reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        let clip = page.scroll.contentView
        for _ in 0..<8 {
            var bounds = clip.bounds
            bounds.origin.y = page.scroll.documentView?.frame.height ?? 0
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            page.scroll.reflectScrolledClipView(clip)
            _ = try await page.frames(10) { false }
        }
        try #require(try await Self.holdsStill(page))
        let line = try #require((260..<280).last { Self.place(of: $0, in: page).map { $0 > 80 && $0 < 400 } ?? false })
        let before = try #require(Self.place(of: line, in: page))
        page.host.rootView = Page.view(
            Self.call(300), reader: page.reader, tab: .transcript,
            chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter), room: true)
        _ = try await page.frames(30) { false }
        let after = try #require(Self.place(of: line, in: page))
        #expect(abs(after - before) < 1, "line \(line) moved from \(before) to \(after)")
    }
}

extension MeetingReplayReaderTests {
    /// The strip's room is the scroller's too, with and without a toolbar: the track and its knob start below the
    /// strip, so the pointer can grab the knob at the page's top (the run audit's note of round 3).
    @Test(arguments: [false, true]) func theScrollerStartsBelowTheStrip(_ toolbar: Bool) throws {
        let page = try Page(
            Self.call(300), tab: .transcript, chapters: MeetingChapterStrip(hasChapters: true, current: Self.chapter))
        defer { page.window.close() }
        if toolbar { Self.withToolbar(page) }
        page.scroll.scrollerStyle = .legacy
        page.scroll.hasVerticalScroller = true
        page.host.layoutSubtreeIfNeeded()
        let scroller = try #require(page.scroll.verticalScroller)
        try #require(!scroller.isHidden)
        // In the window's coordinates, which run up: the strip ends the page's top margin below the scroll view's top.
        let stripBottom = page.scroll.convert(page.scroll.bounds, to: nil).maxY - page.scroll.contentInsets.top
        let track = scroller.convert(scroller.bounds, to: nil)
        let knob = scroller.convert(scroller.rect(for: .knob), to: nil)
        #expect(
            track.maxY <= stripBottom + 0.5, "the track \(track) goes under the strip, which ends at \(stripBottom)")
        #expect(knob.height > 0 && knob.maxY <= stripBottom + 0.5, "the knob \(knob), the strip ends at \(stripBottom)")
    }
}
