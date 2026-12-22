import AppKit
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

    /// A meeting page that plays, above a player's height.
    @MainActor private final class Page {
        let reader: MeetingReplayReader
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
            mouseIsDown: @escaping () -> Bool = { false }
        ) throws {
            reader = MeetingReplayReaderTests.reader(
                Array(segments.prefix(reached ?? segments.count)), mouseIsDown: mouseIsDown)
            host = NSHostingView(
                rootView: Self.view(segments, reader: reader, cited: cited, summary: summary, tab: tab, inset: inset))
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
            summary: MeetingSummaryViewState? = nil, tab: MeetingTab? = nil, inset: CGFloat = 90
        ) -> AnyView {
            AnyView(
                MeetingView(
                    state: state(segments), actions: MeetingViewActions(), citedSegmentID: cited, summary: summary,
                    tab: tab, replay: reader
                )
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: inset) })
        }

        /// Frames for a while, with the call going on.
        func play(for time: Double) async throws {
            let end = ProcessInfo.processInfo.systemUptime + time
            while ProcessInfo.processInfo.systemUptime < end {
                seconds += 0.01
                reader.advance(to: seconds)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        func settles(_ done: () -> Bool) async throws -> Bool {
            try await settle(host) {
                seconds += 0.01
                reader.advance(to: seconds)
                return done()
            }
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
