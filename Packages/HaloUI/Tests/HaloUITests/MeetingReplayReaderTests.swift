import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The transcript following a meeting's playback (add-meeting-replay D1, D2, D4, D5). No window is ordered front.
@Suite(.serialized) @MainActor struct MeetingReplayReaderTests {
    @MainActor final class Clock { var now = 0.0 }

    static func line(_ id: String, _ start: Int, _ end: Int) -> MeetingReplayReader.Line {
        .init(id: id, startMilliseconds: start, endMilliseconds: end)
    }

    private static func text(_ string: String = "We ship on Monday") -> ReadingTextView {
        let view = ReadingTextView(usingTextLayoutManager: true)
        view.string = string
        return view
    }

    /// A reader over `lines` with a view for each, playing.
    static func playing(
        _ lines: [MeetingReplayReader.Line], clock: Clock = Clock()
    ) -> (MeetingReplayReader, [ReadingTextView]) {
        let reader = MeetingReplayReader(now: { clock.now }, mouseIsDown: { false })
        reader.setLines(lines)
        reader.showsTranscript = true
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        let views = lines.map { _ in text() }
        for (line, view) in zip(lines, views) { reader.register(view, lineID: line.id) }
        return (reader, views)
    }

    /// Observed changes a frame asks for arrive in the next turn.
    static func nextTurn() async { for _ in 0..<5 { await Task.yield() } }

    private static let length = ("We ship on Monday" as NSString).length

    // MARK: Ink

    @Test func spokenLinesTurnInkAndLaterOnesInk2() {
        let (reader, views) = Self.playing([Self.line("a", 0, 1_000), Self.line("b", 2_000, 3_000)])
        reader.advance(to: 0.5)
        #expect(views.map(\.appliedBound) == [Self.length, 0])
        reader.advance(to: 1.5)
        #expect(views.map(\.appliedBound) == [Self.length, 0])
        reader.advance(to: 2)
        #expect(views.map(\.appliedBound) == [Self.length, Self.length])
        // Going back makes a line unspoken again.
        reader.advance(to: 1)
        #expect(views.map(\.appliedBound) == [Self.length, 0])
    }

    @Test func bothLinesSpokenAtOnceShowTheirWords() {
        let (reader, views) = Self.playing([
            Self.line("me", 0, 4_000), Self.line("others", 1_000, 3_000), Self.line("later", 5_000, 6_000),
        ])
        reader.highlight = { id, seconds in
            ReadingHighlight(playedUpperBound: id == "me" ? 2 : 7, current: NSRange(location: 0, length: 2))
        }
        reader.advance(to: 2)
        #expect(views.map(\.appliedBound) == [2, 7, 0])
        #expect(views[0].currentRange != nil && views[1].currentRange != nil)
        // The one that ended is whole and has no current word; the other still follows its words.
        reader.advance(to: 3.5)
        #expect(views.map(\.appliedBound) == [2, Self.length, 0])
        #expect(views[1].currentRange == nil)
    }

    /// A click on a word plays on from it. While paused it moves only the playhead, and not when a second click follows.
    @Test func aClickOnAWordGoesToItsLine() throws {
        let (reader, views) = Self.playing([Self.line("a", 0, 1_000), Self.line("b", 2_000, 3_000)])
        var plays: [String] = []
        reader.play = { id, location, play in plays.append("\(id) \(location ?? -1) \(play)") }
        views[1].clicked(at: 4, clickCount: 1, plain: true)
        #expect(plays == ["b 4 true"])

        reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 0)
        var waiting: [DispatchWorkItem] = []
        views[0].schedule = { _, work in waiting.append(work) }
        views[0].clicked(at: 1, clickCount: 1, plain: true)
        #expect(plays.count == 1)
        waiting.removeLast().perform()
        #expect(plays.last == "a 1 false")
        views[0].clicked(at: 1, clickCount: 1, plain: true)
        views[0].cancelPendingClick()
        views[0].clicked(at: 1, clickCount: 2, plain: true)
        for work in waiting { work.perform() }
        #expect(plays.count == 2)

        // A line that the audio no longer reaches has no words to click.
        reader.setLines([Self.line("b", 2_000, 3_000)])
        #expect(!views[0].timed && views[1].timed)
    }

    @Test func theNextAndPreviousLineStart() {
        let (reader, _) = Self.playing([
            Self.line("a", 1_000, 2_000), Self.line("b", 2_000, 4_000), Self.line("c", 2_000, 3_000),
            Self.line("d", 5_000, 6_000),
        ])
        #expect(reader.lineStart(from: 0, forward: true) == 1)
        #expect(reader.lineStart(from: 1, forward: true) == 2)
        #expect(reader.lineStart(from: 2, forward: true) == 5)
        #expect(reader.lineStart(from: 5, forward: true) == nil)
        #expect(reader.lineStart(from: 6, forward: false) == 5)
        #expect(reader.lineStart(from: 5, forward: false) == 2)
        #expect(reader.lineStart(from: 2, forward: false) == 1)
        #expect(reader.lineStart(from: 1, forward: false) == nil)
    }

    @Test func theEndOfPlaybackAndALostRecordingReturnToRest() {
        let (reader, views) = Self.playing([Self.line("a", 0, 1_000), Self.line("b", 2_000, 3_000)])
        reader.advance(to: 2.5)
        reader.update(isAvailable: true, isEngaged: false, isPlaying: false, rate: 1, seeks: 0)
        #expect(views.allSatisfy { $0.appliedBound == -1 })
        // Frames at rest change nothing.
        reader.advance(to: 2.5)
        #expect(views.allSatisfy { $0.appliedBound == -1 })
    }

    @Test func aPausedMeetingKeepsItsInkAndASeekMovesIt() {
        let (reader, views) = Self.playing([Self.line("a", 0, 1_000), Self.line("b", 2_000, 3_000)])
        reader.advance(to: 2.5)
        reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 0)
        #expect(views.map(\.appliedBound) == [Self.length, Self.length])
        reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 1)
        reader.advance(to: 0.5)
        #expect(views.map(\.appliedBound) == [Self.length, 0])
    }

    /// Others lines rest in `ink-2`, so ink is set where they were spoken and taken away after.
    @Test func anInk2LineIsInkWhereItWasSpoken() throws {
        func color(_ view: ReadingTextView, at location: Int) -> NSColor? {
            guard let manager = view.textLayoutManager, let content = manager.textContentManager,
                let at = content.location(content.documentRange.location, offsetBy: location)
            else { return nil }
            var color: NSColor?
            manager.enumerateRenderingAttributes(from: at, reverse: false) { _, attributes, range in
                if range.contains(at) { color = attributes[.foregroundColor] as? NSColor }
                return false
            }
            return color.flatMap(light)
        }
        /// Dynamic colors compare by their light components.
        func light(_ color: NSColor) -> NSColor? {
            var light: NSColor?
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { light = color.usingColorSpace(.sRGB) }
            return light
        }
        let ink = try #require(light(HaloTokens.Color.ink.nsColor))
        let ink2 = try #require(light(HaloTokens.Color.ink2.nsColor))
        let view = Self.text()
        view.textStorage?.setAttributedString(
            DictationDetailScrollView.reading("We ship on Monday", color: HaloTokens.Color.ink2))
        view.playedColor = HaloTokens.Color.ink.nsColor
        let before = try #require(view.textStorage?.copy() as? NSAttributedString)
        view.apply(ReadingHighlight(playedUpperBound: 7, current: nil), rate: 1)
        #expect(color(view, at: 3) == ink)
        #expect(color(view, at: 9) == ink2)
        view.apply(ReadingHighlight(playedUpperBound: 10, current: nil), rate: 1)
        #expect(color(view, at: 8) == ink)
        view.resetHighlight()
        #expect(color(view, at: 3) == nil && color(view, at: 12) == nil)
        #expect(view.textStorage?.isEqual(to: before) == true)
    }

    /// A row built while the meeting plays shows the present at once and does not fade in as the page scrolls.
    @Test func aRowThatScrollsIntoViewShowsThePresentWithoutAFade() {
        PlayerMotion.override = false
        defer { PlayerMotion.override = nil }
        let (reader, _) = Self.playing([Self.line("a", 0, 1_000), Self.line("b", 2_000, 3_000)])
        reader.advance(to: 1.5)
        let late = Self.text()
        late.wantsLayer = true
        reader.register(late, lineID: "a")
        #expect(late.appliedBound == Self.length)
        // A layer keeps a transition under its own key, whatever key it was added with.
        #expect(late.layer?.animationKeys()?.isEmpty != false)
        reader.update(isAvailable: true, isEngaged: false, isPlaying: false, rate: 1, seeks: 0)
        #expect(late.layer?.animationKeys()?.isEmpty == false, "the end of playback fades")
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        reader.advance(to: 1.5)
        // New words in a row lose the old highlight and get it again.
        late.string = "We ship"
        late.resetHighlight()
        reader.register(late, lineID: "a")
        #expect(late.appliedBound == 7)
    }

    @Test func aRowIsNotKeptAndAReusedOneLeavesItsOldLine() async {
        let (reader, views) = Self.playing([Self.line("a", 0, 1_000), Self.line("b", 2_000, 3_000)])
        weak var gone: ReadingTextView?
        autoreleasepool {
            let view = Self.text()
            gone = view
            reader.register(view, lineID: "a")
        }
        for _ in 0..<50 where gone != nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(gone == nil)
        reader.register(views[1], lineID: "a")
        reader.advance(to: 0.5)
        #expect(views[1].appliedBound == Self.length)
        reader.unregister(views[1])
        reader.advance(to: 2.5)
        reader.advance(to: 0)
        #expect(views[1].appliedBound == Self.length)
    }

    // MARK: Work for each frame

    /// Ten seconds of frames over a short call and over one 500 times as long look at the same lines, and write to a
    /// row only when it changes.
    @Test func aFrameCostsTheSameInALongCall() {
        func play(_ count: Int) -> (visits: Int, writes: Int, time: Duration) {
            let lines = (0..<count).map { Self.line("\($0)", $0 * 4_000, $0 * 4_000 + 5_000) }
            let reader = MeetingReplayReader()
            reader.setLines(lines)
            reader.showsTranscript = true
            reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
            let views = lines.prefix(60).map { _ in Self.text() }
            for (line, view) in zip(lines.suffix(60), views) { reader.register(view, lineID: line.id) }
            let start = Double((count - 30) * 4)
            reader.advance(to: start)
            let before = (reader.visits, reader.writes)
            let time = ContinuousClock().measure {
                for frame in 1...600 { reader.advance(to: start + Double(frame) / 60) }
            }
            withExtendedLifetime(views) {}
            return (reader.visits - before.0, reader.writes - before.1, time)
        }
        let short = play(60)
        let long = play(30_000)
        print("600 frames: 60 lines \(short.time), 30,000 lines \(long.time)")
        #expect(short.visits == long.visits)
        #expect(short.writes == long.writes)
        // One line starts about every four seconds, and two are spoken at once for one second in four.
        #expect(long.visits < 600 * 2)
        #expect(long.writes <= 3)
        #expect(long.time / 600 < timingBudget(.milliseconds(1)))
    }

    // MARK: Following

    @Test func aSeekAndAPauseFollowAgainAndOnlyAScrollWhilePlayingStops() {
        let (reader, _) = Self.playing([Self.line("a", 0, 1_000)])
        #expect(!reader.canJump)
        reader.userScrolled()
        #expect(!reader.isFollowing && reader.canJump)
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 2, seeks: 0)
        #expect(!reader.isFollowing)
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 2, seeks: 1)
        #expect(reader.isFollowing)
        reader.userScrolled()
        reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 2, seeks: 1)
        #expect(reader.isFollowing)
        reader.userScrolled()
        #expect(reader.isFollowing && !reader.canJump)
        // Scrolling the summary is not scrolling the transcript.
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 2, seeks: 1)
        reader.showsTranscript = false
        reader.userScrolled()
        #expect(reader.isFollowing)
    }

    /// The line that started last is the one followed, at most twice a second, and only a few times while it stays
    /// out of view.
    @Test func aLineOutOfViewIsAskedForAtMostTwiceASecond() async {
        let clock = Clock()
        let (reader, views) = Self.playing(
            [Self.line("a", 0, 60_000), Self.line("b", 1_000, 60_000), Self.line("c", 70_000, 80_000)], clock: clock)
        withExtendedLifetime(views) {}
        var serials: [Int] = []
        var last = -Double.infinity
        for frame in 0..<600 {
            clock.now = Double(frame) / 60
            reader.advance(to: 2 + clock.now)
            await Self.nextTurn()
            if let target = reader.target, target.serial != serials.last {
                serials.append(target.serial)
                #expect(target.lineID == "b" && !target.isTall)
                #expect(clock.now - last >= 0.5)
                last = clock.now
            }
        }
        #expect(serials.count == MeetingReplayReader.targetTries)
        // The next line gets its own tries.
        reader.advance(to: 71)
        await Self.nextTurn()
        #expect(reader.target?.lineID == "c")
    }

    @Test func beforeTheFirstLineThePageShowsIt() async {
        let (reader, views) = Self.playing([Self.line("a", 5_000, 6_000)])
        withExtendedLifetime(views) {}
        reader.advance(to: 1)
        await Self.nextTurn()
        #expect(reader.target?.lineID == "a")
    }

    @Test func nothingScrollsOnTheSummaryTabNorAfterAScrollOfTheSameFrame() async {
        let clock = Clock()
        let (reader, views) = Self.playing([Self.line("a", 0, 60_000)], clock: clock)
        withExtendedLifetime(views) {}
        reader.showsTranscript = false
        reader.advance(to: 1)
        await Self.nextTurn()
        #expect(reader.target == nil)
        // The person scrolls between the frame and the turn that would scroll the page.
        reader.showsTranscript = true
        reader.advance(to: 2)
        reader.userScrolled()
        await Self.nextTurn()
        #expect(reader.target == nil)
        // Jump to Playing does not wait for the interval.
        reader.jumpToPlaying()
        await Self.nextTurn()
        #expect(reader.target?.lineID == "a" && reader.isFollowing)
    }

    /// A line taller than the page is in view when its top is, or it would be asked for without end.
    @Test func aTallLineIsAskedForOnceAndGoesToTheTop() async {
        let clock = Clock()
        let (reader, _) = Self.playing([Self.line("tall", 0, 60_000)], clock: clock)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let page = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 4_000))
        let tall = Self.text()
        tall.frame = NSRect(x: 0, y: 1_000, width: 300, height: 900)
        page.addSubview(tall)
        scroll.documentView = page
        reader.register(tall, lineID: "tall")
        reader.advance(to: 1)
        await Self.nextTurn()
        #expect(reader.target?.isTall == true)
        let serial = reader.target?.serial
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_000))
        for frame in 1..<300 {
            clock.now = Double(frame) / 60
            reader.advance(to: 1 + clock.now)
        }
        await Self.nextTurn()
        #expect(reader.target?.serial == serial)
    }

    @Test(arguments: [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification])
    func onlyAScrollOfTheRowsOwnPageStopsFollowing(_ name: Notification.Name) {
        let (reader, views) = Self.playing([Self.line("a", 0, 60_000)])
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let page = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        views[0].frame = NSRect(x: 0, y: 0, width: 300, height: 20)
        page.addSubview(views[0])
        scroll.documentView = page
        NotificationCenter.default.post(name: name, object: NSScrollView())
        #expect(reader.isFollowing)
        NotificationCenter.default.post(name: name, object: scroll)
        #expect(!reader.isFollowing)
        // With no row built, the page is still known.
        reader.jumpToPlaying()
        reader.unregister(views[0])
        NotificationCenter.default.post(name: name, object: scroll)
        #expect(!reader.isFollowing)
    }

    // MARK: The page

    private static let zone = TimeZone(secondsFromGMT: 0)!

    static func segments(_ texts: [String]) -> [MeetingSegmentInput] {
        texts.enumerated().map { index, text in
            MeetingSegmentInput(
                id: "s\(index)", speaker: index % 3 == 2 ? .me : .others, startMilliseconds: index * 4_000,
                endMilliseconds: index * 4_000 + 3_500, text: text, isFinal: true)
        }
    }

    static func state(_ segments: [MeetingSegmentInput], phase: MeetingPhase = .done) -> MeetingViewState {
        MeetingViewState.make(
            MeetingViewInput(
                id: "m", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_652_120),
                durationMilliseconds: 1_200_000, language: .init(id: "en", name: "English"), phase: phase,
                segments: segments, timeZone: zone, locale: Locale(identifier: "en_US")))
    }

    static func reader(
        _ segments: [MeetingSegmentInput], mouseIsDown: @escaping () -> Bool = { false },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) -> MeetingReplayReader {
        let reader = MeetingReplayReader(now: now, mouseIsDown: mouseIsDown)
        reader.setLines(
            segments.map { line($0.id, $0.startMilliseconds, $0.endMilliseconds) })
        reader.update(isAvailable: true, isEngaged: false, isPlaying: false, rate: 1, seeks: 0)
        return reader
    }

    static func host(_ view: some View, width: CGFloat = 800, height: CGFloat = 600) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// The view that shows a line's words, in the scroll view; SwiftUI can hold a second, hidden one.
    private static func words(_ index: Int, in scroll: NSScrollView) -> NSRect? {
        all(ReadingTextView.self, in: scroll).first {
            $0.string.hasPrefix("Segment \(index) ") && !$0.isHiddenOrHasHiddenAncestor
        }.map { $0.convert($0.bounds, to: scroll) }
    }

    /// The scroll view between the toolbar and the player; its content can run under both.
    private static func page(of scroll: NSScrollView) -> (top: CGFloat, bottom: CGFloat) {
        let clip = scroll.contentView.frame
        return (clip.minY + scroll.contentInsets.top, clip.maxY - scroll.contentInsets.bottom)
    }

    static func shows(_ index: Int, in scroll: NSScrollView) -> Bool {
        let page = page(of: scroll)
        return words(index, in: scroll).map { $0.minY >= page.top - 1 && $0.maxY <= page.bottom + 1 } ?? false
    }

    /// How far down the page a line's words stand, as SwiftUI counts an anchor: 0 at its top, 1 at its bottom.
    static func place(_ index: Int, in scroll: NSScrollView) -> CGFloat? {
        let page = page(of: scroll)
        return words(index, in: scroll).map { ($0.minY - page.top) / (page.bottom - page.top - $0.height) }
    }

    /// Other suites share the main thread and can hold it for seconds, so a wait also gets its turns, not only its time.
    static func settle(_ view: NSView, until done: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        var turns = 0
        while ContinuousClock.now < deadline || turns < 200 {
            turns += 1
            view.layoutSubtreeIfNeeded()
            if done() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// The page opens with `Text` and takes the text views once the audio is ready, so a difference would move the
    /// page under the reader.
    @Test(arguments: [300.0, 560, 680])
    func aRowMeasuresAsTheTextItReplaces(_ width: CGFloat) {
        let texts = [
            "Yes.",
            "One thing I noticed is that the progress label still says preparing after the export starts, and the "
                + "people who tried it thought it had stopped, so they chose it again.",
            "今日は会議の議事録を確認します。次の議題に進みましょう。よろしくお願いします。来週の予定も決めましょう。",
            (0..<5_000).map { "word\($0)" }.joined(separator: " "),
        ]
        func height(_ view: some View) -> CGFloat {
            NSHostingController(rootView: view.frame(width: width)).sizeThatFits(
                in: CGSize(width: width, height: 1_000_000)
            ).height
        }
        for text in texts {
            let row = MeetingRow(
                id: "a", speaker: .me, time: "0:01", speakerName: "Me", showsSpeaker: true, text: text,
                textToken: HaloTokens.Color.ink, speakerHint: nil)
            let plain = height(MeetingRowPlainText(row: row, cited: false))
            #expect(
                height(MeetingRowText(row: row, cited: false, reader: MeetingReplayReader(), menuItems: { [] }))
                    == plain)
        }
    }

    /// With the gutters beside the words, and with them above; with memory's Remember… and without.
    @Test(arguments: [760.0, 420], [false, true])
    func thePageLooksTheSameWhenItsAudioIsReady(_ width: CGFloat, _ remembers: Bool) throws {
        let segments = Self.segments([
            "Good morning.",
            "The export is ready, and the only open question is whether support has the new help page by Thursday.",
            "Then I'm comfortable.", "Agreed.",
        ])
        var actions = MeetingViewActions()
        if remembers { actions.remember = { _, _ in } }
        func image(_ replay: MeetingReplayReader?) throws -> NSBitmapImageRep {
            let (window, host) = Self.host(
                MeetingView(state: Self.state(segments), actions: actions, replay: replay), width: width)
            defer { window.close() }
            #expect(Self.all(ReadingTextView.self, in: host).isEmpty == (replay == nil))
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return image
        }
        let before = try image(nil)
        let after = try image(Self.reader(segments))
        var different = 0
        for y in 0..<before.pixelsHigh {
            for x in 0..<before.pixelsWide {
                let a = before.colorAt(x: x, y: y)?.brightnessComponent ?? 0
                let b = after.colorAt(x: x, y: y)?.brightnessComponent ?? 0
                if abs(a - b) > 0.1 { different += 1 }
            }
        }
        #expect(different == 0)
    }

    private static let long = segments((0..<300).map { "Segment \($0) with a few more words" })

    /// A cited line opens on the page, also when SwiftUI has not built it yet: in the middle on macOS 27, and at the
    /// page's edge on macOS 26, where SwiftUI's jump ignores its anchor (add-meeting-replay task 1.23).
    @Test func aCitedLineOpensOnThePage() async throws {
        let (window, host) = Self.host(
            MeetingView(
                state: Self.state(Self.long), actions: MeetingViewActions(), citedSegmentID: "s150",
                replay: Self.reader(Self.long)
            )
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 90) })
        defer { window.close() }
        let scroll = try #require(Self.all(NSScrollView.self, in: host).first)
        #expect(try await Self.settle(host) { Self.shows(150, in: scroll) })
        if #available(macOS 27.0, *) {
            let place = try #require(Self.place(150, in: scroll))
            #expect(abs(place - 0.5) < 0.05, "\(place)")
        }
    }

    /// The page scrolls itself to the line being spoken, above the player, and goes on following; a wheel stops it. A
    /// jump puts the line about a third down on macOS 27, and at the page's edge on macOS 26 (add-meeting-replay
    /// task 1.23).
    @Test(arguments: [true, false])
    func thePageFollowsUntilThePersonScrolls(_ reduceMotion: Bool) async throws {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let reader = Self.reader(Self.long)
        let (window, host) = Self.host(
            MeetingView(state: Self.state(Self.long), actions: MeetingViewActions(), replay: reader)
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 90) })
        defer { window.close() }
        let scroll = try #require(Self.all(NSScrollView.self, in: host).first)
        #expect(scroll.contentInsets.bottom == 90)
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        #expect(
            try await Self.settle(host) {
                reader.advance(to: 600.5)
                return Self.shows(150, in: scroll)
            })
        if #available(macOS 27.0, *) {
            let place = try #require(Self.place(150, in: scroll))
            #expect(abs(place - 0.33) < 0.05, "\(place)")
        }
        #expect(reader.isFollowing)
        let wheel = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0))
        scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        #expect(try await Self.settle(host) { !reader.isFollowing })
        // What the person scrolled to stays, whatever plays.
        let target = reader.target
        reader.advance(to: 1_000.5)
        await Self.nextTurn()
        #expect(reader.target == target)
    }

    /// A line takes a click but neither the first focus nor a Tab, and Space in it plays.
    @Test func aLineIsNotATabStopAndSpaceInItPlays() throws {
        let segments = Self.segments(["One", "Two"])
        let reader = Self.reader(segments)
        var toggles = 0
        reader.toggle = { toggles += 1 }
        let (window, host) = Self.host(
            MeetingView(state: Self.state(segments), actions: MeetingViewActions(), replay: reader))
        defer { window.close() }
        #expect(!(window.firstResponder is NSText))
        let lines = Self.all(ReadingTextView.self, in: host)
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { !$0.canBecomeKeyView && $0.acceptsFirstResponder })
        lines[0].keyDown(
            with: try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        #expect(toggles == 1)
    }

    /// The line actions button beside each line is a Tab stop, with the audio ready or not: without VoiceOver it is the
    /// only key to Remember Line… and Redact… on a line. It is there while either can be chosen: Redact… once the meeting
    /// is done, Remember Line… while Memory is offered. SwiftUI keeps one key view proxy for each control the focus can
    /// reach and moves the focus there with Keyboard navigation on; a window off screen takes no Tab, so this counts the
    /// proxies.
    @Test(arguments: [false, true])
    func theLineActionsCanTakeTheFocus(_ replays: Bool) {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let segments = Self.segments(["One", "Two", "Three"])
        func stops(remembers: Bool, phase: MeetingPhase) -> Int {
            var actions = MeetingViewActions()
            if remembers { actions.remember = { _, _ in } }
            let (window, host) = Self.host(
                MeetingView(
                    state: Self.state(segments, phase: phase), actions: actions,
                    replay: replays ? Self.reader(segments) : nil))
            defer { window.close() }
            return all(host).count { String(describing: type(of: $0)) == "KeyViewProxy" }
        }
        let without = stops(remembers: false, phase: .writing)
        #expect(without > 0)
        #expect(stops(remembers: false, phase: .done) == without + segments.count)
        #expect(stops(remembers: true, phase: .done) == without + segments.count)
        #expect(stops(remembers: true, phase: .writing) == without + segments.count)
    }

    /// VoiceOver still reads a line as one element, with Play from Here, and not the text view inside it. A done meeting
    /// adds Redact…, which asks first, and memory adds Remember Line…. The tree walk sets AppKit's process-wide flags for
    /// an assistive client, as `PlateAccessibilityTests` does, and puts them back.
    @Test(arguments: [false, true], [MeetingPhase.done, .writing])
    func voiceOverReadsALineOnceAndCanPlayFromIt(_ remembers: Bool, _ phase: MeetingPhase) throws {
        let value = Self.accessibilityValue
        let tree = { Self.accessibilityTree($0) }
        let segments = Self.segments(["Good morning"])
        let reader = Self.reader(segments)
        var played: [String] = []
        reader.play = { id, location, plays in if plays, location == nil { played.append(id) } }
        var remembered: [String] = []
        var meetingActions = MeetingViewActions()
        if remembers { meetingActions.remember = { id, _ in remembered.append(id) } }
        let (window, host) = Self.host(
            MeetingView(state: Self.state(segments, phase: phase), actions: meetingActions, replay: reader))
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        host.layoutSubtreeIfNeeded()
        let elements = tree(host)
        #expect(!elements.contains { $0 is ReadingTextView })
        let line = try #require(
            elements.first { value($0, "accessibilityLabel") as? String == "Others, 0:00, Good morning" })
        let actions = value(line, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        let redacts = phase == .done
        let expected =
            [MeetingViewState.playFromHere] + (remembers ? [MeetingViewState.rememberLine] : [])
            + (redacts ? [MeetingViewState.redact] : [])
        #expect(actions.map(\.name) == expected)
        for action in actions where action.name != MeetingViewState.redact {
            Self.perform(action)
        }
        #expect(played == ["s0"])
        #expect(remembered == (remembers ? ["s0"] : []))
    }

    /// A line's actions for VoiceOver run the row's own Remember Line… and Redact…, each once. The page opens its question
    /// from Redact… (a sheet, which a window off screen does not show).
    @Test(arguments: [false, true], [false, true])
    func aLinesActionsRunItsOwn(_ remembers: Bool, _ redacts: Bool) throws {
        var remembered = 0
        var redacted = 0
        let row = MeetingRow(
            id: "s0", speaker: .others, time: "0:00", speakerName: "Jon", showsSpeaker: true, text: "Good morning",
            textToken: HaloTokens.Color.ink, speakerHint: nil)
        let (window, host) = Self.host(
            MeetingRowView(
                row: row, collapsed: false, cited: false, replay: nil, openSpeakers: nil, menuItems: { [] },
                remember: remembers ? { remembered += 1 } : nil, redact: redacts ? { redacted += 1 } : nil))
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        host.layoutSubtreeIfNeeded()
        let actions = Self.accessibilityTree(host).flatMap {
            Self.accessibilityValue($0, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        }
        let expected = (remembers ? [MeetingViewState.rememberLine] : []) + (redacts ? [MeetingViewState.redact] : [])
        #expect(Set(actions.map(\.name)) == Set(expected))
        #expect(actions.count == expected.count)
        actions.forEach(Self.perform)
        #expect(remembered == (remembers ? 1 : 0))
        #expect(redacted == (redacts ? 1 : 0))
    }

    /// A line of a speaker the final pass told apart also offers Speakers…, which opens the sheet at that speaker:
    /// Play from Here, Speakers…, then the line's own actions, each run once.
    @Test func aSeparatedSpeakersLineOffersSpeakers() throws {
        let segments = Self.segments(["Good morning"])
        let reader = Self.reader(segments)
        var ran: [String] = []
        reader.play = { id, location, plays in if plays, location == nil { ran.append("play \(id)") } }
        let row = MeetingRow(
            id: "s0", speaker: .others, time: "0:00", speakerName: "Jon", showsSpeaker: true, text: "Good morning",
            textToken: HaloTokens.Color.ink, speakerHint: nil)
        let (window, host) = Self.host(
            MeetingRowView(
                row: row, collapsed: false, cited: false, replay: reader, openSpeakers: { ran.append("speakers") },
                menuItems: { [] }, remember: { ran.append("remember") }, redact: { ran.append("redact") }))
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        host.layoutSubtreeIfNeeded()
        let actions = Self.accessibilityTree(host).flatMap {
            Self.accessibilityValue($0, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        }
        #expect(
            actions.map(\.name) == [
                MeetingViewState.playFromHere, MeetingSpeakersSheetState.menuTitle, MeetingViewState.rememberLine,
                MeetingViewState.redact,
            ])
        actions.forEach(Self.perform)
        #expect(ran == ["play s0", "speakers", "remember", "redact"])
    }

    /// The button's menu, the row's menu and VoiceOver take one list: Remember Line… while Memory is offered and runs
    /// the remembering, then Redact…, which runs the redaction and is dimmed without it.
    @Test func theLineActionsAreOneList() throws {
        var ran: [String] = []
        let both = MeetingRowView.lineActions(remember: { ran.append("remember") }, redact: { ran.append("redact") })
        #expect(both.map(\.title) == [MeetingViewState.rememberLine, MeetingViewState.redact])
        #expect(both.map(\.isDestructive) == [false, true])
        for action in both { action.run?() }
        #expect(ran == ["remember", "redact"])
        let writing = MeetingRowView.lineActions(remember: { ran.append("remember") }, redact: nil)
        #expect(writing.map(\.title) == [MeetingViewState.rememberLine, MeetingViewState.redact])
        #expect(writing[1].run == nil)
        let withoutMemory = MeetingRowView.lineActions(remember: nil, redact: { ran.append("redact") })
        #expect(withoutMemory.map(\.title) == [MeetingViewState.redact])
        let redact = try #require(withoutMemory.first?.run)
        redact()
        #expect(ran == ["remember", "redact", "redact"])
    }

    /// The line's words end before the button beside them, at both widths, so the button never covers a word.
    @Test(arguments: [760.0, 420]) func theWordsStayClearOfTheLineActions(_ width: CGFloat) {
        let segments = Self.segments([
            "The export is ready, and the only open question is whether support has the new help page by Thursday.",
            "Agreed.",
        ])
        let (window, host) = Self.host(
            MeetingView(state: Self.state(segments), actions: MeetingViewActions(), replay: Self.reader(segments)),
            width: width)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let buttons = Self.all(NSView.self, in: host)
            .filter { String(describing: type(of: $0)) == "KeyViewProxy" }
            .map { $0.convert($0.bounds, to: host) }
            .filter { $0.minX > host.bounds.width / 2 }
        // SwiftUI keeps a hidden layout of each line beside the shown one at a narrow width.
        let lines = Self.all(ReadingTextView.self, in: host).filter { !$0.isHiddenOrHasHiddenAncestor }
            .map { $0.convert($0.bounds, to: host) }
        #expect(buttons.count == segments.count)
        #expect(lines.count == segments.count)
        // The buttons stand at the trailing edge, and no line reaches under one.
        let edge = buttons.map(\.minX).min() ?? 0
        #expect(lines.allSatisfy { $0.maxX <= edge })
    }

    /// The button beside a line is not an element of its own: VoiceOver reads the line once, with its actions, and the
    /// page has no more menu buttons than one without line actions.
    @Test func theLineActionsButtonIsNoSecondElement() {
        let segments = Self.segments(["Good morning", "Agreed."])
        func menuButtons(_ phase: MeetingPhase, remembers: Bool) -> Int {
            var actions = MeetingViewActions()
            if remembers { actions.remember = { _, _ in } }
            let (window, host) = Self.host(
                MeetingView(
                    state: Self.state(segments, phase: phase), actions: actions, replay: Self.reader(segments)))
            defer { window.close() }
            let app = NSApplication.shared
            let enhanced = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
            app.setValue(true, forKey: "accessibilityEnabled")
            app.perform(enhanced, with: NSNumber(value: true))
            defer {
                app.perform(enhanced, with: NSNumber(value: false))
                app.setValue(false, forKey: "accessibilityEnabled")
            }
            host.layoutSubtreeIfNeeded()
            let elements = Self.accessibilityTree(host)
            let label = { Self.accessibilityValue($0, "accessibilityLabel") as? String }
            #expect(!elements.contains { label($0) == MeetingViewState.lineActions })
            let roles = [NSAccessibility.Role.popUpButton.rawValue, NSAccessibility.Role.menuButton.rawValue]
            return elements.count { roles.contains(Self.accessibilityValue($0, "accessibilityRole") as? String ?? "") }
        }
        #expect(menuButtons(.done, remembers: true) == menuButtons(.writing, remembers: false))
    }

    static func accessibilityValue(_ element: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
    }

    static func accessibilityTree(_ element: NSObject, _ depth: Int = 0) -> [NSObject] {
        let children = depth < 40 ? accessibilityValue(element, "accessibilityChildren") as? [Any] ?? [] : []
        return [element] + children.compactMap { $0 as? NSObject }.flatMap { accessibilityTree($0, depth + 1) }
    }

    static func perform(_ action: NSAccessibilityCustomAction) {
        if let handler = action.handler {
            _ = handler()
        } else {
            _ = (action.target as? NSObject)?.perform(action.selector, with: action)
        }
    }

    @Test func theTextsMenuHasTheLinesOwnActions() throws {
        var redacted = 0
        let view = Self.text()
        view.extraItems = {
            [MenuAction.item("Redact…") { redacted += 1 }, MenuAction.item("Off", isEnabled: false) {}]
        }
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        for timed in [false, true] {
            view.timed = timed
            let menu = try #require(view.menu(for: event))
            menu.update()
            let item = try #require(menu.items.first { $0.title == "Redact…" })
            #expect(item.isEnabled)
            #expect(menu.items.first { $0.title == "Off" }?.isEnabled == false)
            #expect(menu.items.contains { $0.title == "Play from Here" } == timed)
            menu.performActionForItem(at: menu.index(of: item))
        }
        #expect(redacted == 2)
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
