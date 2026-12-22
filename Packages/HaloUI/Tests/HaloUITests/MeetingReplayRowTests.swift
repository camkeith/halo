import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The rows' ink and line breaks on the page, and which line it goes to (add-meeting-replay D1, D4, D5). In the
/// reader's suite, for its helpers and because both set the process-wide motion switch.
extension MeetingReplayReaderTests {
    private static func lines(_ count: Int) -> [MeetingSegmentInput] {
        segments((0..<count).map { "Line \($0) with a few more words" })
    }

    private static func row(_ view: NSView, _ index: Int) -> ReadingTextView? {
        all(ReadingTextView.self, in: view).first { $0.string.hasPrefix("Line \(index) ") }
    }

    private static func light(_ color: NSColor?) -> NSColor? {
        var light: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { light = color?.usingColorSpace(.sRGB) }
        return light
    }

    /// The color a row's first letter is drawn in.
    private static func drawn(_ view: ReadingTextView?) -> NSColor? {
        guard let view, let manager = view.textLayoutManager,
            let start = manager.textContentManager?.documentRange.location
        else { return nil }
        var color: NSColor?
        manager.enumerateRenderingAttributes(from: start, reverse: false) { _, attributes, range in
            if range.contains(start) { color = attributes[.foregroundColor] as? NSColor }
            return false
        }
        return light(color ?? view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
    }

    private static let ink = light(HaloTokens.Color.ink.nsColor)
    private static let ink2 = light(HaloTokens.Color.ink2.nsColor)

    /// A page with one line at a place of its own, without SwiftUI.
    @MainActor private final class Column {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        private let page: FlippedView

        init(height: CGFloat = 4_000, page pageHeight: CGFloat = 200) {
            scroll.frame.size.height = pageHeight
            page = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: height))
            scroll.documentView = page
        }

        func add(_ words: String, _ y: CGFloat, height: CGFloat = 20) -> ReadingTextView {
            let view = ReadingTextView(usingTextLayoutManager: true)
            view.textContainerInset = .zero
            view.isVerticallyResizable = false
            view.string = words
            view.frame = NSRect(x: 0, y: y, width: 300, height: height)
            page.addSubview(view)
            return view
        }
    }

    // MARK: Ink

    /// Both sides are ink once spoken and `ink-2` before; at rest each has its own ink.
    @Test func bothSidesDarkenOnThePage() {
        let segments = Self.lines(6)
        let reader = Self.reader(segments)
        let (window, host) = Self.host(
            MeetingView(state: Self.state(segments), actions: MeetingViewActions(), replay: reader))
        defer { window.close() }
        func colors() -> [NSColor?] { (0..<6).map { Self.drawn(Self.row(host, $0)) } }
        let (ink, ink2) = (Self.ink, Self.ink2)
        #expect(colors() == [ink2, ink2, ink, ink2, ink2, ink])
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        reader.advance(to: 9)
        #expect(colors() == [ink, ink, ink, ink2, ink2, ink2])
        reader.update(isAvailable: true, isEngaged: false, isPlaying: false, rate: 1, seeks: 0)
        #expect(colors() == [ink2, ink2, ink, ink2, ink2, ink])
    }

    /// A cited line rests in ink whoever said it, also when its row was built before the citation.
    @Test func aCitedLineIsInk() throws {
        let segments = Self.lines(3)
        let (window, host) = Self.host(
            MeetingView(
                state: Self.state(segments), actions: MeetingViewActions(), citedSegmentID: "s1",
                replay: Self.reader(segments)))
        defer { window.close() }
        #expect(Self.drawn(Self.row(host, 1)) == Self.ink && Self.drawn(Self.row(host, 0)) == Self.ink2)

        let row = MeetingRow(
            id: "a", speaker: .others, time: "0:01", speakerName: "Others", showsSpeaker: true, text: "We ship",
            textToken: HaloTokens.Color.ink2, speakerHint: nil)
        let reader = MeetingReplayReader()
        let built = NSHostingView(rootView: MeetingRowText(row: row, cited: false, reader: reader, menuItems: { [] }))
        built.frame = NSRect(x: 0, y: 0, width: 300, height: 40)
        built.layoutSubtreeIfNeeded()
        let view = try #require(Self.all(ReadingTextView.self, in: built).first)
        #expect(Self.drawn(view) == Self.ink2)
        built.rootView = MeetingRowText(row: row, cited: true, reader: reader, menuItems: { [] })
        built.layoutSubtreeIfNeeded()
        #expect(Self.drawn(view) == Self.ink)
    }

    /// The same lines at other times while paused: no frame comes, so the rows change at once. A line is spoken to its
    /// end at the very moment it ends, and the order the lines come in does not matter.
    @Test func movedLinesRedrawTheirRowsWithoutAFrame() {
        let reader = MeetingReplayReader()
        reader.highlight = { _, _ in ReadingHighlight(playedUpperBound: 2, current: nil) }
        let view = ReadingTextView(usingTextLayoutManager: true)
        view.string = "We ship"
        reader.register(view, lineID: "a")
        reader.setLines([Self.line("b", 5_000, 6_000), Self.line("a", 0, 1_000)])
        reader.update(isAvailable: true, isEngaged: true, isPlaying: false, rate: 1, seeks: 0)
        reader.advance(to: 0.999)
        #expect(view.appliedBound == 2)
        reader.advance(to: 1)
        #expect(view.appliedBound == 7)
        reader.setLines([Self.line("b", 5_000, 6_000), Self.line("a", 2_000, 3_000)])
        #expect(view.appliedBound == 0)
        // Frames find the lines in order of their start.
        reader.setLines([Self.line("c", 9_000, 9_500), Self.line("a", 4_000, 5_000), Self.line("b", 0, 500)])
        reader.advance(to: 1.5)
        reader.advance(to: 4.5)
        #expect(view.appliedBound == 2)
    }

    // MARK: The rows

    /// `Text` keeps a short last word company and has its own rules for other scripts; each of these wrapped
    /// elsewhere before the rows had the same rules. A dictation's text keeps its own.
    @Test(arguments: [
        (430.0, "question ready, I a/b so export the say question don't the question before"),
        (380, "größer Übergabe für und Donnerstag. Ja, Übergabe nächsten"),
        (460, "и мы ещё сегодня йод обсудим мы сегодня обсудим вопросы. обсудим"),
        (350, "、今日は「はい」ちょっと次の確認します。確認します。、"), (310, "进入今天进入议题。ABC会议记录，我们会议记录，"),
    ])
    func aRowBreaksItsLinesWhereTextDoes(_ width: CGFloat, _ text: String) throws {
        func image(_ view: some View) throws -> NSBitmapImageRep {
            let (window, host) = Self.host(
                view.frame(width: width, height: 80, alignment: .topLeading).background(Color.white), width: width,
                height: 80)
            defer { window.close() }
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return image
        }
        let row = MeetingRow(
            id: "a", speaker: .me, time: "0:01", speakerName: "Me", showsSpeaker: true, text: text,
            textToken: HaloTokens.Color.ink, speakerHint: nil)
        let before = try image(MeetingRowPlainText(row: row, cited: false))
        let after = try image(
            MeetingRowText(row: row, cited: false, reader: MeetingReplayReader(), menuItems: { [] })
                .fixedSize(horizontal: false, vertical: true))
        var different = 0
        for y in 0..<before.pixelsHigh {
            for x in 0..<before.pixelsWide {
                let a = before.colorAt(x: x, y: y)?.brightnessComponent ?? 0
                let b = after.colorAt(x: x, y: y)?.brightnessComponent ?? 0
                if abs(a - b) > 0.1 { different += 1 }
            }
        }
        #expect(different == 0)
        let dictated = DictationDetailScrollView.reading(text).attribute(.paragraphStyle, at: 0, effectiveRange: nil)
        #expect((dictated as? NSParagraphStyle)?.lineBreakStrategy == [])
    }

    /// Corrected words take their own height.
    @Test func changedWordsAreMeasuredAgain() async throws {
        var segments = Self.lines(2)
        let reader = Self.reader(segments)
        let host = NSHostingView(
            rootView: MeetingView(state: Self.state(segments), actions: MeetingViewActions(), replay: reader))
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        host.layoutSubtreeIfNeeded()
        #expect(Self.row(host, 0)?.frame.height == 20)
        segments[0].text += String(repeating: " and words", count: 60)
        host.rootView = MeetingView(state: Self.state(segments), actions: MeetingViewActions(), replay: reader)
        #expect(try await Self.settle(host) { (Self.row(host, 0)?.frame.height ?? 0) > 60 })
    }

    /// Remember Line… with memory on, first, for the whole line even when some words are selected.
    @Test(arguments: [false, true]) func theWordsMenuOnThePageHasRedact(_ remembers: Bool) {
        let segments = Self.lines(1)
        var remembered: [String] = []
        var actions = MeetingViewActions()
        if remembers { actions.remember = { id, _ in remembered.append(id) } }
        let (window, host) = Self.host(
            MeetingView(state: Self.state(segments), actions: actions, replay: Self.reader(segments)))
        defer { window.close() }
        let items = Self.row(host, 0)?.extraItems() ?? []
        #expect(items.map(\.title) == (remembers ? [MeetingViewState.rememberLine] : []) + [MeetingViewState.redact])
        if remembers, let first = items.first, let action = first.action {
            NSApp.sendAction(action, to: first.target, from: first)
            #expect(remembered == [segments[0].id])
        }
    }

    /// The button is there exactly while the page stands away from a call that plays.
    @Test func jumpToPlayingShowsWhileThereIsSomethingToDo() async throws {
        let reader = Self.reader(Self.lines(1))
        reader.showsTranscript = true
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 0)
        let host = NSHostingView(rootView: JumpToPlayingButton(replay: reader))
        #expect(host.fittingSize.width == 0)
        reader.userScrolled()
        #expect(try await Self.settle(host) { host.fittingSize.width > 10 })
        reader.jumpToPlaying()
        #expect(try await Self.settle(host) { host.fittingSize.width == 0 })
    }

    // MARK: Where the page goes

    /// The page runs under the player, so a line there is out of view.
    @Test func aLineBehindThePlayerIsAskedFor() async {
        let (reader, _) = Self.playing([Self.line("a", 0, 60_000)])
        let column = Column()
        column.scroll.automaticallyAdjustsContentInsets = false
        column.scroll.contentInsets = NSEdgeInsets(top: 30, left: 0, bottom: 90, right: 0)
        column.scroll.contentView.scroll(to: .zero)
        let view = column.add("We ship", 60)
        reader.register(view, lineID: "a")
        reader.advance(to: 1)
        await Self.nextTurn()
        #expect(reader.target == nil)
        view.frame.origin.y = 150
        reader.advance(to: 1.1)
        await Self.nextTurn()
        #expect(reader.target?.lineID == "a")
    }

    /// The page's scroll to a citation is not the person's, however late it comes.
    @Test func aLateScrollToACitationIsNotThePersons() async throws {
        let clock = Clock()
        let (reader, _) = Self.playing([Self.line("a", 0, 60_000)], clock: clock)
        let column = Column()
        reader.register(column.add("We ship", 1_000), lineID: "a")
        reader.advance(to: 1)
        reader.holdTarget()
        clock.now += 1.5
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: 900))
        #expect(reader.isFollowing)
        // Its line is in view and the layouts after it are done, so the next move is the person's.
        reader.advance(to: 1.1)
        #expect(try await Self.settle(column.scroll) { !reader.isHoldingForLayout })
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))
        #expect(!reader.isFollowing)
    }

    /// A jump that never reaches its line is given up: the page walks toward it `walkLimit` times or to its end, then
    /// tries its jumps again, and the next move is the person's. The 4,000 point page ends after 24 steps of 160; the
    /// 10,000 point one has room for all 40 (`walkLimit`).
    @Test(arguments: [(CGFloat(4_000), 24), (CGFloat(10_000), 40)])
    func aJumpThatNeverArrivesIsGivenUp(_ height: CGFloat, _ steps: Int) async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, _) = Self.playing([Self.line("a", 0, 1_000), Self.line("b", 2_000, 600_000)], clock: clock)
        let column = Column(height: height)
        reader.register(column.add("We ship", 20), lineID: "a")
        reader.advance(to: 0.5)
        await Self.nextTurn()
        #expect(reader.target == nil)
        // "b" has no view on the page, which SwiftUI never builds: a jump, the walk, and the jump's other tries.
        var (walks, misses) = (0, 0)
        for _ in 0..<(steps + MeetingReplayReader.targetTries) {
            clock.now += 1
            reader.advance(to: 3)
            await Self.nextTurn()
            if reader.scroll(to: try #require(reader.target)) { walks += 1 } else { misses += 1 }
        }
        #expect(reader.target?.serial == steps + MeetingReplayReader.targetTries)
        #expect(walks == steps)
        #expect(misses == MeetingReplayReader.targetTries)
        clock.now += 1
        // The grace after the last walk ends on a still layout pass after 100 ms.
        #expect(try await Self.settle(column.scroll) { !reader.isHoldingForLayout })
        let y = column.scroll.contentView.bounds.minY
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: y - 100))
        #expect(reader.isFollowing, "the last try can still arrive")
        reader.advance(to: 3)
        #expect(try await Self.settle(column.scroll) { !reader.isHoldingForLayout })
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: y - 200))
        #expect(!reader.isFollowing)
    }

    /// SwiftUI's jump can leave a line it has not built where it guessed the rows above add up to, and does not move
    /// when asked again. The page walks toward it by most of a page, past the jump's tries, until the line is built,
    /// and the rows SwiftUI then places do not stop following.
    @Test(arguments: [true, false]) func thePageWalksToALineSwiftUIHasNotBuilt(_ reduceMotion: Bool) async throws {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let lines = [Self.line("t", 0, 600_000)] + (1...5).map { Self.line("r\($0)", 700_000 + $0, 800_000) }
        let (reader, _) = Self.playing(lines, clock: clock)
        let column = Column()
        for index in 1...5 {
            reader.register(column.add("Row \(index)", 3_000 + CGFloat(index) * 30), lineID: "r\(index)")
        }
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: 3_000))
        // Playing the rows in view, then a seek far back.
        reader.advance(to: 700.5)
        await Self.nextTurn()
        #expect(reader.target == nil)
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 1)
        var walked: [CGFloat] = []
        var serial = 0
        for _ in 0..<(MeetingReplayReader.targetTries + 2) {
            clock.now += 1
            reader.advance(to: 1)
            await Self.nextTurn()
            let target = try #require(reader.target)
            guard target.serial != serial else { break }
            serial = target.serial
            let before = column.scroll.contentView.bounds.minY
            if reader.scroll(to: target) { walked.append(column.scroll.contentView.bounds.minY - before) }
        }
        // The first try is SwiftUI's jump; every other one walks up by 0.8 of the 200 point page at once, also with
        // motion, as SwiftUI's jump goes.
        #expect(walked == Array(repeating: -160, count: MeetingReplayReader.targetTries + 1))
        #expect(reader.isFollowing)
        // One more step: SwiftUI builds the line where the page is while it moves, the line is in view, which ends the
        // jump, and SwiftUI then moves the page by 30 points as it places the rows above.
        clock.now += 1
        reader.advance(to: 1)
        await Self.nextTurn()
        #expect(reader.scroll(to: try #require(reader.target)))
        let y = column.scroll.contentView.bounds.minY
        reader.register(column.add("The line", y + 40), lineID: "t")
        clock.now += 0.1
        reader.advance(to: 1)
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: y + 30))
        #expect(reader.isFollowing)
    }

    /// A page of rows "r1" to "r5" at 9,000 points, in view, with lines "t" and "u" before them that SwiftUI never
    /// builds; then a seek back to "t". `page` is the height of the scroll view.
    private static func walkingPage(_ clock: Clock, page: CGFloat = 200) async -> (MeetingReplayReader, Column) {
        let lines =
            [Self.line("t", 0, 10_000), Self.line("u", 10_000, 600_000)]
            + (1...5).map { Self.line("r\($0)", 700_000 + $0, 800_000) }
        let (reader, _) = Self.playing(lines, clock: clock)
        let column = Column(height: 10_000, page: page)
        for index in 1...5 {
            reader.register(column.add("Row \(index)", 9_000 + CGFloat(index) * 30), lineID: "r\(index)")
        }
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: 9_000))
        reader.advance(to: 700.5)
        await Self.nextTurn()
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 1)
        return (reader, column)
    }

    /// One step of following at `seconds`: whether the page walked, missed, or asked for nothing new.
    private static func step(
        _ reader: MeetingReplayReader, _ clock: Clock, at seconds: Double, serial: inout Int
    ) async -> Bool? {
        clock.now += 1
        reader.advance(to: seconds)
        await Self.nextTurn()
        guard let target = reader.target, target.serial != serial else { return nil }
        serial = target.serial
        return reader.scroll(to: target)
    }

    /// The person moved the page away from where a step went once its grace is over (VoiceOver, a dragged selection):
    /// following stops and the walk takes no further step. A move within the step's own range is still the walk's.
    @Test func aMoveAwayFromAWalkIsThePersons() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, column) = await Self.walkingPage(clock)
        var serial = 0
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == false)
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == true)
        let y = column.scroll.contentView.bounds.minY
        #expect(y == 8_840)
        // In the grace, SwiftUI places the rows it built.
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: y - 300))
        #expect(reader.isFollowing)
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        #expect(try await Self.settle(column.scroll) { !reader.isHoldingForLayout })
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: y + 100))
        #expect(reader.isFollowing)
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: y - 400))
        #expect(!reader.isFollowing)
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == nil)
        #expect(column.scroll.contentView.bounds.minY == y - 400)
    }

    /// SwiftUI's jump can come in two moves: the line shows after the first, and the next layout moves the page again as
    /// the rows built there are measured. Both are the page's own, and a move after them is the person's.
    @Test func aJumpsSecondMoveIsNotThePersons() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, column) = await Self.walkingPage(clock)
        let clip = column.scroll.contentView
        var serial = 0
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == false)
        clip.scroll(to: NSPoint(x: 0, y: 4_900))
        reader.register(column.add("The line", 5_000), lineID: "t")
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == nil)
        clip.scroll(to: NSPoint(x: 0, y: 4_935))
        #expect(reader.isFollowing)
        #expect(try await Self.settle(column.scroll) { !reader.isHoldingForLayout })
        clip.scroll(to: NSPoint(x: 0, y: 4_970))
        #expect(!reader.isFollowing)
    }

    /// SwiftUI's jump comes before a walk: for a line whose row went away before the page got to it, and for the next
    /// line while the last one's jump is still on its way.
    @Test func aWalkComesOnlyAfterAJump() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, column) = await Self.walkingPage(clock)
        // "t" is built far above, so the reader asks to scroll to it; the row is gone before the page gets there.
        let row = column.add("The line", 100)
        reader.register(row, lineID: "t")
        clock.now += 1
        reader.advance(to: 1)
        await Self.nextTurn()
        var serial = try #require(reader.target).serial
        #expect(reader.target?.isWalk == false)
        row.isHidden = true
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == false, "a jump first")
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == true, "then the walk")
        // "u" starts while the page is still on its way to "t".
        #expect(await Self.step(reader, clock, at: 11, serial: &serial) == false, "a jump first")
        #expect(await Self.step(reader, clock, at: 11, serial: &serial) == true, "then the walk")
    }

    /// A line that came into view and left it again has its whole walk again, here 18 steps up to the page's top
    /// after 39.
    @Test func aLineBackInViewWalksAgain() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, column) = await Self.walkingPage(clock)
        var serial = 0
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == false)
        for _ in 1..<MeetingReplayReader.walkLimit {
            #expect(await Self.step(reader, clock, at: 1, serial: &serial) == true)
        }
        let y = column.scroll.contentView.bounds.minY
        #expect(y == 2_760)
        // SwiftUI builds it in view, which ends the jump, and later takes the row away again.
        let row = column.add("The line", y + 40)
        reader.register(row, lineID: "t")
        clock.now += 1
        reader.advance(to: 1)
        await Self.nextTurn()
        row.isHidden = true
        var walked = 0
        while let step = await Self.step(reader, clock, at: 1, serial: &serial) { walked += step ? 1 : 0 }
        #expect(walked == 18)
        #expect(column.scroll.contentView.bounds.minY == 0)
    }

    /// A step lands on a whole point, as every other scroll of the reader does, also on a page whose height is not.
    @Test func aStepLandsOnAWholePoint() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, column) = await Self.walkingPage(clock, page: 201)
        var serial = 0
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == false)
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == true)
        // 0.8 of 201 is 160.8.
        #expect(column.scroll.contentView.bounds.minY == 8_839)
    }

    /// A line SwiftUI built away from the page during a walk is scrolled to, as any built line is, and not walked to;
    /// when SwiftUI takes that row away again before the page gets there, the walk goes on.
    @Test func aLineBuiltDuringAWalkIsScrolledTo() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, column) = await Self.walkingPage(clock)
        var serial = 0
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == false)
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == true)
        let row = column.add("The line", 100)
        reader.register(row, lineID: "t")
        clock.now += 1
        reader.advance(to: 1)
        await Self.nextTurn()
        let target = try #require(reader.target)
        #expect(target.serial == serial + 1)
        #expect(!target.isWalk)
        serial = target.serial
        // Gone before the page got there.
        row.isHidden = true
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == true)
        #expect(column.scroll.contentView.bounds.minY == 8_680)
    }

    /// No step for a line between two rows SwiftUI built: the page is there already, so the jump's tries go on.
    @Test func aLineBetweenBuiltRowsIsNotWalkedTo() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, _) = Self.playing(
            [Self.line("a", 0, 10_000), Self.line("b", 10_000, 20_000), Self.line("c", 20_000, 30_000)], clock: clock)
        let column = Column()
        reader.register(column.add("Row a", 1_000), lineID: "a")
        reader.register(column.add("Row c", 1_060), lineID: "c")
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_000))
        reader.advance(to: 0.5)
        await Self.nextTurn()
        #expect(reader.target == nil)
        var serial = 0
        #expect(await Self.step(reader, clock, at: 10.5, serial: &serial) == false)
        #expect(await Self.step(reader, clock, at: 10.5, serial: &serial) == false)
        #expect(column.scroll.contentView.bounds.minY == 1_000)
    }

    /// A row SwiftUI keeps hidden is not a shown line: the page still walks toward a line that has only such a row.
    @Test func aHiddenRowIsNotShown() async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, column) = await Self.walkingPage(clock)
        let hidden = column.add("The line", 9_010)
        hidden.isHidden = true
        reader.register(hidden, lineID: "t")
        var serial = 0
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == false)
        #expect(await Self.step(reader, clock, at: 1, serial: &serial) == true)
        #expect(column.scroll.contentView.bounds.minY == 8_840)
    }

    /// A line has its own walk: after one line used up all 40 steps, the next line, and Jump to Playing for the same
    /// line, walk again.
    @Test(arguments: [false, true]) func everyLineWalksAgain(_ jumps: Bool) async throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let clock = Clock()
        let (reader, column) = await Self.walkingPage(clock)
        var serial = 0
        var steps: [Bool] = []
        while let walked = await Self.step(reader, clock, at: 1, serial: &serial) { steps.append(walked) }
        #expect(steps.count { $0 } == MeetingReplayReader.walkLimit)
        #expect(steps.count { !$0 } == MeetingReplayReader.targetTries)
        let y = column.scroll.contentView.bounds.minY
        #expect(y == 9_000 - 160 * CGFloat(MeetingReplayReader.walkLimit))
        if jumps { reader.jumpToPlaying() }
        let seconds = jumps ? 1.0 : 11
        #expect(await Self.step(reader, clock, at: seconds, serial: &serial) == false)
        #expect(await Self.step(reader, clock, at: seconds, serial: &serial) == true)
        #expect(column.scroll.contentView.bounds.minY == y - 160)
        #expect(reader.isFollowing)
    }

    /// Jump to Playing moves also when the line used up its scrolls, and a line that came into view has them back.
    @Test func aLineGetsItsScrollsBack() async {
        let clock = Clock()
        let (reader, _) = Self.playing([Self.line("a", 0, 60_000)], clock: clock)
        let view = Column().add("We ship", 900)
        let column = view.enclosingScrollView
        reader.register(view, lineID: "a")
        func play() async {
            for _ in 0..<6 {
                clock.now += 1
                reader.advance(to: 1)
                await Self.nextTurn()
            }
        }
        await play()
        #expect(reader.target?.serial == MeetingReplayReader.targetTries)
        reader.jumpToPlaying()
        await Self.nextTurn()
        #expect(reader.target?.serial == MeetingReplayReader.targetTries + 1)
        await play()
        let used = reader.target?.serial ?? 0
        view.frame.origin.y = 20
        await play()
        #expect(reader.target?.serial == used)
        view.frame.origin.y = 900
        await play()
        #expect(reader.target?.serial == used + MeetingReplayReader.targetTries)
        withExtendedLifetime(column) {}
    }

    /// While one side talks on and the other says short things, the page comes back to the words spoken now.
    @Test func aLongLineIsFollowedAgainAfterAShortReply() async throws {
        let clock = Clock()
        let lines = [
            Self.line("long", 0, 100_000), Self.line("yes", 10_000, 11_000), Self.line("ok", 14_000, 15_500),
            Self.line("no", 22_000, 23_000),
            Self.line("so", 24_500, 25_000),
        ]
        let (reader, _) = Self.playing(lines, clock: clock)
        let column = Column()
        // One word to a line, so the words go down the page as they are spoken.
        let words = (0..<100).map { _ in "word" }.joined(separator: "\n")
        let long = column.add(words, 0, height: 1_600)
        reader.register(long, lineID: "long")
        let replies = ["yes", "ok", "no", "so"].enumerated().map {
            column.add($0.element, 1_600 + CGFloat($0.offset) * 30)
        }
        for (view, id) in zip(replies, ["yes", "ok", "no", "so"]) { reader.register(view, lineID: id) }
        // A word a second.
        reader.highlight = { id, seconds in
            id == "long" ? ReadingHighlight(playedUpperBound: Int(seconds) * 5 + 4, current: nil) : nil
        }
        var log: [(line: String, at: Double)] = []
        var position = 0.0
        func play(to end: Double) async {
            while position < end {
                position += 0.1
                clock.now += 0.1
                reader.advance(to: position)
                await Self.nextTurn()
                guard let target = reader.target, target.serial != log.count else { continue }
                log.append((target.lineID, position))
                _ = reader.scroll(to: target)
            }
        }
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        await play(to: 10.5)
        #expect(log.map(\.line) == ["yes"])
        // The reply ended at 11 s, and the page left for it at 10 s: it comes back 3 s after that and not before.
        await play(to: 21)
        #expect(log.map(\.line).prefix(2) == ["yes", "long"] && !log.contains { $0.line == "ok" }, "\(log)")
        #expect(abs(log[1].at - log[0].at - MeetingReplayReader.returnInterval) < 0.2, "\(log)")
        let row = try #require(long.rect(ofTextRange: NSRange(location: 21 * 5, length: 1)))
        let shown = column.scroll.contentView.bounds
        #expect(shown.intersects(long.convert(row, to: column.scroll.documentView)))
        // Two replies soon after each other do not take the page back and forth.
        await play(to: 40)
        for (last, next) in zip(log, log.dropFirst()) where last.line != next.line {
            #expect(next.at - last.at > MeetingReplayReader.returnInterval - 0.2, "\(log)")
        }
        #expect(log.last?.line == "long")
        // While its spoken words are in view nothing scrolls.
        let moves = log.count
        column.scroll.contentView.scroll(
            to: NSPoint(x: 0, y: long.rect(ofTextRange: NSRange(location: 200, length: 1))!.minY - 20))
        reader.jumpToPlaying()
        await play(to: 43)
        #expect(log.count == moves, "\(log)")
        // A seek is the person's choice and does not wait.
        position = 10.4
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 1)
        await play(to: 10.6)
        position = 60
        reader.update(isAvailable: true, isEngaged: true, isPlaying: true, rate: 1, seeks: 2)
        let sought = log.count
        await play(to: 60.8)
        #expect(log.count == sought + 1 && log.last?.line == "long", "\(log)")
    }

    /// Without word times any part of the long line counts as the words being spoken, so the page stays.
    @Test func aLongLineThatStillShowsMovesNothing() async {
        let clock = Clock()
        let (reader, _) = Self.playing([Self.line("long", 0, 100_000), Self.line("yes", 10_000, 11_000)], clock: clock)
        let column = Column()
        let long = column.add("We ship", 0, height: 1_600)
        let reply = column.add("yes", 1_600)
        reader.register(long, lineID: "long")
        reader.register(reply, lineID: "yes")
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_500))
        for second in 11...30 {
            clock.now += 1
            reader.advance(to: Double(second))
            await Self.nextTurn()
        }
        #expect(reader.target == nil)
        column.scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_700))
        reader.jumpToPlaying()
        await Self.nextTurn()
        #expect(reader.target?.lineID == "long")
    }
}
