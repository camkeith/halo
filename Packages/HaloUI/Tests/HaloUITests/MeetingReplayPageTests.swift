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

        func press(_ code: UInt16, _ key: Int) {
            let characters = String(UnicodeScalar(key)!)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                sendEvent(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: code == 49 ? [] : [.function], timestamp: 0,
                        windowNumber: windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
            }
        }

        func space() { press(49, 32) }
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
        let scroll: NSScrollView
        var seconds = 0.5
        var toggles = 0

        var y: CGFloat { scroll.contentView.bounds.minY }
        var texts: [ReadingTextView] { all(ReadingTextView.self, in: host) }

        init(
            _ segments: [MeetingSegmentInput], cited: String? = nil, summary: MeetingSummaryViewState? = nil,
            tab: MeetingTab? = nil, reached: Int? = nil, mouseIsDown: @escaping () -> Bool = { false }
        ) throws {
            reader = MeetingReplayReaderTests.reader(
                Array(segments.prefix(reached ?? segments.count)), mouseIsDown: mouseIsDown)
            host = NSHostingView(
                rootView: Self.view(segments, reader: reader, cited: cited, summary: summary, tab: tab))
            window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            scroll = try #require(all(NSScrollView.self, in: host).first)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            reader.toggle = { [weak self] in self?.toggles += 1 }
            reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        }

        static func view(
            _ segments: [MeetingSegmentInput], reader: MeetingReplayReader, cited: String? = nil,
            summary: MeetingSummaryViewState? = nil, tab: MeetingTab? = nil
        ) -> AnyView {
            AnyView(
                MeetingView(
                    state: state(segments), actions: MeetingViewActions(), citedSegmentID: cited, summary: summary,
                    tab: tab, replay: reader
                )
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 90) })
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

        /// Whether a line stands between the top and the player.
        func shows(_ index: Int) -> Bool {
            texts.contains {
                guard $0.string.hasPrefix("Segment \(index) "), !$0.isHiddenOrHasHiddenAncestor else { return false }
                let line = $0.convert($0.bounds, to: scroll)
                return line.minY >= -1 && line.maxY <= bottom + 1
            }
        }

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
        #expect(try await page.settles { page.shows(50) })
        // Past the reader's own scroll.
        try await page.play(for: 0.6)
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

    /// Another size, or a line above that gets more words, moves the page without the person.
    @Test func aLayoutIsNotThePerson() async throws {
        PlayerMotion.override = false
        defer { PlayerMotion.override = nil }
        var segments = Self.call(300)
        let page = try Page(segments)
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
            page.host.rootView = Page.view(segments, reader: page.reader)
            try await page.play(for: 0.3)
            #expect(page.reader.isFollowing, "line \(index)")
        }
        let playing = Int(page.seconds) / 4
        #expect(try await page.settles { page.shows(playing) })
        // And back, which makes the page shorter.
        page.host.rootView = Page.view(Self.call(300), reader: page.reader)
        try await page.play(for: 0.8)
        #expect(page.reader.isFollowing)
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
        page.window.press(125, NSDownArrowFunctionKey)
        #expect(try await Self.settle(page.host) { page.y == 40 })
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
