import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The player in the Dictations detail (add-transcript-player D11, D12): the sticky row, reading highlight, the glide
/// planner and word clicks. Reduce Motion is pinned per test through `PlayerMotion.override`.
@Suite(.serialized) @MainActor struct DetailPlayerRowTests {
    private static let clock = DictationsClock(
        now: Date(timeIntervalSince1970: 1_796_310_000), locale: Locale(identifier: "en_GB"),
        timeZone: TimeZone(secondsFromGMT: 0)!)

    private func state(text: String, player: TranscriptPlayerState?) -> DictationDetailState {
        let input = DictationDetailInput(
            id: "a", createdAt: Date(timeIntervalSince1970: 1_796_306_520), rawText: text, appName: "Notes",
            audioMilliseconds: 12_000, language: "English", engine: "Parakeet Ultra", decodeMilliseconds: 210,
            player: player)
        return DictationsViewState.detail(input, showFineness: true, clock: Self.clock)
    }

    private func host(
        _ text: String, player: TranscriptPlayerState?, actions: DictationsActions = DictationsActions()
    ) throws -> (NSWindow, DictationDetailScrollView) {
        let hosting = NSHostingView(
            rootView: DictationDetailView(state: state(text: text, player: player), actions: actions))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        hosting.layoutSubtreeIfNeeded()
        let scroll = try #require(Self.all(DictationDetailScrollView.self, in: hosting).first)
        scroll.layoutSubtreeIfNeeded()
        return (window, scroll)
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        if let match = view as? T { found.append(match) }
        for child in view.subviews { found += all(type, in: child) }
        return found
    }

    private static let longText = (1...120).map { "Line \($0) of the dictation about the harbor report." }
        .joined(separator: "\n")

    // MARK: Sticky row

    @Test func thePlayerRowSticksUnderTheTopWhileTheTextScrolls() throws {
        let (window, scroll) = try host(Self.longText, player: TranscriptPlayerState(id: "a", duration: 12))
        defer { window.close() }
        let row = scroll.playerRow
        #expect(!row.isHidden)
        #expect(row.superview === scroll.documentView)
        #expect(scroll.playerView.isDescendant(of: row))
        #expect(!row.isStuck)
        let resting = row.frame.minY
        let top = scroll.contentView.bounds.minY + scroll.contentInsets.top
        #expect(resting > top)

        scroll.contentView.scroll(to: NSPoint(x: 0, y: 900))
        scroll.reflectScrolledClipView(scroll.contentView)
        let visibleTop = scroll.contentView.bounds.minY + scroll.contentInsets.top
        #expect(row.isStuck)
        #expect(abs(row.frame.minY - visibleTop) < 0.5)
        #expect(row.frame.height == TranscriptPlayerView.height + 2 * StickyPlayerRow.padding)

        scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(!row.isStuck)
        #expect(abs(row.frame.minY - resting) < 0.5)
        // Still one scroll view and TextKit 2.
        #expect(Self.all(NSScrollView.self, in: try #require(window.contentView)).count == 1)
        #expect(scroll.textView.textLayoutManager != nil)
    }

    /// A user scroll while playing shows Jump to Playing centered at the bottom of the detail, not at its origin.
    @Test func jumpToPlayingSitsCenteredAtTheBottom() throws {
        let playing = TranscriptPlayerState(id: "a", duration: 12, isPlaying: true, isEngaged: true)
        let (window, scroll) = try host(Self.longText, player: playing)
        defer { window.close() }
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        scroll.layoutSubtreeIfNeeded()
        let button = scroll.jumpButton
        #expect(!button.isHidden)
        #expect(button.frame.width > 0)
        #expect(abs(button.frame.midX - scroll.bounds.midX) < 1)
        let fromBottom = scroll.isFlipped ? scroll.bounds.maxY - button.frame.maxY : button.frame.minY
        #expect(abs(fromBottom - HaloTokens.Spacing.lg) < 1)

        // Under the floating sidebar the column starts after the left inset, so the button centers on the column.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 200, bottom: 0, right: 0)
        scroll.tile()
        #expect(abs(button.frame.midX - (200 + (scroll.bounds.width - 200) / 2)) < 1)
    }

    @Test func theRowHasNoStrokeOrShadowAndTheGroundFill() throws {
        let (window, scroll) = try host(Self.longText, player: TranscriptPlayerState(id: "a", duration: 12))
        defer { window.close() }
        let row = scroll.playerRow
        row.updateLayer()
        let layer = try #require(row.layer)
        #expect(layer.borderWidth == 0)
        #expect(layer.shadowOpacity == 0)
        var ground: CGColor?
        row.effectiveAppearance.performAsCurrentDrawingAppearance {
            ground = HaloTokens.Color.ground.nsColor.cgColor
        }
        #expect(layer.backgroundColor == ground)
    }

    @Test func withoutAudioThereIsNoRow() throws {
        let (window, scroll) = try host("Send the report today.", player: nil)
        defer { window.close() }
        #expect(scroll.playerRow.isHidden)
    }

    /// The detail updates on every Copy and every new dictation: typing in the search field or a selection in the text
    /// keeps the focus, whether the dictation has audio or not.
    @Test func updatesLeaveTheKeyboardFocusWhereItIs() throws {
        let player = TranscriptPlayerState(id: "a", duration: 12)
        for shown in [nil, player] {
            let (window, scroll) = try host(Self.longText, player: shown)
            defer { window.close() }
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
            window.contentView?.addSubview(field)
            for target in [scroll.textView, field] as [NSView] {
                try #require(window.makeFirstResponder(target))
                let focused = window.firstResponder
                #expect(focused !== scroll.playerView.speedChip)
                scroll.update(state: state(text: Self.longText, player: nil), actions: DictationsActions())
                #expect(window.firstResponder === focused)
                scroll.update(state: state(text: Self.longText, player: player), actions: DictationsActions())
                #expect(window.firstResponder === focused)
            }
        }
    }

    @Test func voiceOverReadsThePlayerBetweenTheHeaderAndTheText() throws {
        let (window, scroll) = try host(Self.longText, player: TranscriptPlayerState(id: "a", duration: 12))
        defer { window.close() }
        let stack = try #require(scroll.documentView)
        let children = try #require(stack.accessibilityChildren()).compactMap { $0 as? NSObject }
        let playerIndex = try #require(
            children.firstIndex { ($0 as? NSView)?.isDescendant(of: scroll.playerRow) == true })
        let textIndex = try #require(children.firstIndex { $0 === scroll.textView })
        #expect(playerIndex < textIndex)
    }

    // MARK: Reading highlight

    /// The rendering foreground color at each UTF-16 location, nil where none is set.
    private static func renderedColors(_ reading: ReadingTextView) -> [Int: NSColor] {
        guard let manager = reading.textLayoutManager, let content = manager.textContentManager else { return [:] }
        var colors: [Int: NSColor] = [:]
        let length = (reading.string as NSString).length
        for location in 0..<length {
            guard let at = content.location(content.documentRange.location, offsetBy: location) else { continue }
            manager.enumerateRenderingAttributes(from: at, reverse: false) { _, attributes, range in
                if let color = attributes[.foregroundColor] as? NSColor,
                    range.contains(at) || range.location.compare(at) == .orderedSame
                {
                    colors[location] = color
                }
                return false
            }
        }
        return colors
    }

    private static func reading(_ text: String, width: CGFloat = 600) -> ReadingTextView {
        let reading = ReadingTextView(usingTextLayoutManager: true)
        reading.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        reading.textContainer?.lineFragmentPadding = 0
        reading.textContainer?.widthTracksTextView = true
        reading.wantsLayer = true
        reading.string = text
        reading.timed = true
        return reading
    }

    /// Dynamic colors compare by their resolved light components.
    private static func isInk2(_ color: NSColor?) -> Bool {
        guard let color else { return false }
        var same = false
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            let a = color.usingColorSpace(.sRGB)
            let b = HaloTokens.Color.ink2.nsColor.usingColorSpace(.sRGB)
            same = a != nil && a == b
        }
        return same
    }

    @Test func playedWordsTurnInkAndTheTextStorageIsUnchanged() throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let reading = Self.reading("Send the report today")
        let before = try #require(reading.textStorage?.copy() as? NSAttributedString)
        reading.apply(ReadingHighlight(playedUpperBound: 8, current: NSRange(location: 5, length: 3)), rate: 1)
        var colors = Self.renderedColors(reading)
        #expect(colors[0] == nil)
        #expect(colors[7] == nil)
        #expect(Self.isInk2(colors[9]))
        #expect(Self.isInk2(colors[20]))
        // The playhead moves on: only the delta changes.
        reading.apply(ReadingHighlight(playedUpperBound: 15, current: NSRange(location: 9, length: 6)), rate: 1)
        colors = Self.renderedColors(reading)
        #expect(colors[12] == nil)
        #expect(Self.isInk2(colors[16]))
        // A seek back turns played words light again.
        reading.apply(ReadingHighlight(playedUpperBound: 4, current: NSRange(location: 0, length: 4)), rate: 1)
        colors = Self.renderedColors(reading)
        #expect(Self.isInk2(colors[6]))
        #expect(reading.textStorage?.isEqual(to: before) == true)
        // End of playback: plain ink again.
        reading.apply(nil, rate: 1)
        #expect(Self.renderedColors(reading).isEmpty)
        #expect(reading.appliedBound == -1)
    }

    @Test func aNewShownTextStartsPlain() throws {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let player = TranscriptPlayerState(id: "a", duration: 12, isEngaged: true)
        let (window, scroll) = try host("Send the report today", player: player)
        defer { window.close() }
        scroll.reading.apply(ReadingHighlight(playedUpperBound: 8, current: NSRange(location: 5, length: 3)), rate: 1)
        #expect(!Self.renderedColors(scroll.reading).isEmpty)
        // Undo AI Edit, a Retry or Correct… changes the shown text.
        scroll.update(state: state(text: "Send the report to Ana today", player: player), actions: DictationsActions())
        #expect(scroll.reading.appliedBound == -1)
        #expect(Self.renderedColors(scroll.reading).isEmpty)
        #expect(scroll.textView.string == "Send the report to Ana today")
    }

    @Test func engagingFadesTheTextExceptUnderReduceMotion() {
        PlayerMotion.override = false
        defer { PlayerMotion.override = nil }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let moving = Self.reading("Send the report today")
        window.contentView?.wantsLayer = true
        window.contentView?.addSubview(moving)
        #expect(moving.layer != nil)
        moving.apply(ReadingHighlight(playedUpperBound: 4, current: NSRange(location: 0, length: 4)), rate: 1)
        // Core Animation files every transition under kCATransition, whatever key it was added with.
        #expect(moving.layer?.animation(forKey: kCATransition) is CATransition)
        // Disengaging (the end of playback) fades back to plain ink.
        moving.layer?.removeAllAnimations()
        moving.apply(nil, rate: 1)
        #expect(moving.layer?.animation(forKey: kCATransition) is CATransition)

        PlayerMotion.override = true
        let still = Self.reading("Send the report today")
        window.contentView?.addSubview(still)
        #expect(still.layer != nil)
        still.apply(ReadingHighlight(playedUpperBound: 4, current: NSRange(location: 0, length: 4)), rate: 1)
        #expect(still.layer?.animationKeys() == nil)
    }

    /// The fill follows its word when the text reflows (a window resize or the sidebar), not only on the next word.
    @Test func theFillFollowsItsWordWhenTheTextReflows() throws {
        let reading = Self.reading("alpha beta gamma delta epsilon zeta eta theta", width: 600)
        let text = reading.string as NSString
        let theta = text.range(of: "theta")
        reading.apply(ReadingHighlight(playedUpperBound: NSMaxRange(theta), current: theta), rate: 1)
        let wide = try #require(reading.rect(ofTextRange: theta))
        #expect(abs(reading.currentFill.frame.minY - wide.minY) < 0.5)

        reading.setFrameSize(NSSize(width: 90, height: 400))
        reading.layout()
        let narrow = try #require(reading.rect(ofTextRange: theta))
        #expect(narrow.minY > wide.minY)
        #expect(abs(reading.currentFill.frame.minY - narrow.minY) < 0.5)
        #expect(abs(reading.currentFill.frame.minX - (narrow.minX - 2)) < 0.5)
    }

    /// Like a system slider, the contour and the speed chip join the Tab loop only with keyboard navigation on, so a
    /// window never opens with the contour's ring drawn at rest; a click still focuses them.
    @Test func theContourAndChipJoinTheTabLoopOnlyWithKeyboardNavigation() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 200), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        let views: [NSView] = [
            WaveformView(frame: NSRect(x: 0, y: 0, width: 400, height: 60)),
            SpeedChip(frame: NSRect(x: 420, y: 0, width: 60, height: 28)),
        ]
        for view in views {
            window.contentView?.addSubview(view)
            #expect(view.acceptsFirstResponder)
            #expect(view.canBecomeKeyView == NSApp.isFullKeyboardAccessEnabled)
        }
    }

    // MARK: Glide planner

    @Test func theFillJumpsToAWordOnTheNextLineFragment() throws {
        let reading = Self.reading("alpha beta gamma delta epsilon zeta eta theta", width: 90)
        let text = reading.string as NSString
        let first = try #require(reading.rect(ofTextRange: text.range(of: "alpha")))
        let neighbor = try #require(reading.rect(ofTextRange: text.range(of: "beta")))
        let nextLine = try #require(reading.rect(ofTextRange: text.range(of: "theta")))
        #expect(abs(first.midY - neighbor.midY) < 1)
        #expect(nextLine.midY > first.midY + 1)
        #expect(GlidePlanner.glide(from: first, to: neighbor, milliseconds: 400, rate: 1, reduceMotion: false) == 0.14)
        #expect(GlidePlanner.glide(from: first, to: nextLine, milliseconds: 400, rate: 1, reduceMotion: false) == nil)
    }

    @Test func theGlideIsCappedAndJumpsWhenTooShort() {
        let a = CGRect(x: 0, y: 0, width: 40, height: 20)
        let b = CGRect(x: 50, y: 0, width: 40, height: 20)
        #expect(GlidePlanner.glide(from: a, to: b, milliseconds: 2_000, rate: 1, reduceMotion: false) == 0.14)
        // 240 ms at 1x is on screen 240 ms: half is 120 ms.
        #expect(GlidePlanner.glide(from: a, to: b, milliseconds: 240, rate: 1, reduceMotion: false) == 0.12)
        // At 3x the same word is on screen 80 ms: half is 40 ms, under 50 ms, so it jumps.
        #expect(GlidePlanner.glide(from: a, to: b, milliseconds: 240, rate: 3, reduceMotion: false) == nil)
        #expect(GlidePlanner.glide(from: nil, to: b, milliseconds: 400, rate: 1, reduceMotion: false) == nil)
        #expect(GlidePlanner.glide(from: a, to: b, milliseconds: 400, rate: 1, reduceMotion: true) == nil)
    }

    // MARK: Word clicks

    private final class Clicks {
        var actions: [(Int, Bool)] = []
        var scheduled: [DispatchWorkItem] = []

        /// Runs what the main queue would run once the double-click interval passed.
        func elapse() {
            for work in scheduled where !work.isCancelled { work.perform() }
            scheduled = []
        }
    }

    private static func clickable(playing: Bool) -> (ReadingTextView, Clicks) {
        let reading = reading("Send the report today")
        let clicks = Clicks()
        reading.isPlaying = playing
        reading.wordAction = { clicks.actions.append(($0, $1)) }
        reading.schedule = { _, work in clicks.scheduled.append(work) }
        return (reading, clicks)
    }

    @Test func anIdleClickMovesOnlyThePlayheadAfterTheDoubleClickInterval() {
        let (reading, clicks) = Self.clickable(playing: false)
        reading.clicked(at: 10, clickCount: 1, plain: true)
        #expect(clicks.actions.isEmpty)
        clicks.elapse()
        #expect(clicks.actions.count == 1)
        #expect(clicks.actions.first?.0 == 10)
        #expect(clicks.actions.first?.1 == false)
    }

    @Test func anIdleDoubleClickSelectsTheWordAndLeavesThePlayheadAndTextAlone() {
        let (reading, clicks) = Self.clickable(playing: false)
        reading.clicked(at: 10, clickCount: 1, plain: true)
        // The second mouse-down of the double-click, then its click after the selection loop selected the word.
        reading.cancelPendingClick()
        reading.setSelectedRange(NSRange(location: 9, length: 6))
        reading.clicked(at: 10, clickCount: 2, plain: true)
        clicks.elapse()
        #expect(clicks.actions.isEmpty)
        #expect(reading.appliedBound == -1)
        #expect(reading.selectedRange() == NSRange(location: 9, length: 6))
    }

    @Test func aClickWhilePlayingSeeksAtOnceAndKeepsPlaying() {
        let (reading, clicks) = Self.clickable(playing: true)
        reading.clicked(at: 10, clickCount: 1, plain: true)
        #expect(clicks.scheduled.isEmpty)
        #expect(clicks.actions.count == 1)
        #expect(clicks.actions.first?.1 == true)
    }

    @Test func aDragSelectionOrAModifiedClickSeeksNowhere() {
        let (reading, clicks) = Self.clickable(playing: true)
        reading.setSelectedRange(NSRange(location: 0, length: 4))
        reading.clicked(at: 2, clickCount: 1, plain: true)
        reading.setSelectedRange(NSRange(location: 2, length: 0))
        reading.clicked(at: 2, clickCount: 1, plain: false)
        #expect(clicks.actions.isEmpty)
        #expect(clicks.scheduled.isEmpty)
    }

    // MARK: Following and keys

    private static let playing = TranscriptPlayerState(id: "a", duration: 12, isPlaying: true, isEngaged: true)

    /// A wheel event, a gesture or a scroller drag: AppKit announces each as a live scroll.
    @Test(arguments: [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification])
    func aUserScrollWhilePlayingStopsFollowingAndAWordClickResumesIt(_ name: Notification.Name) throws {
        let (window, scroll) = try host(Self.longText, player: Self.playing)
        defer { window.close() }
        #expect(scroll.following)
        NotificationCenter.default.post(name: name, object: scroll)
        #expect(!scroll.following)
        #expect(!scroll.jumpButton.isHidden)
        scroll.reading.wordAction(5, true)
        #expect(scroll.following)
        #expect(scroll.jumpButton.isHidden)

        NotificationCenter.default.post(name: name, object: scroll)
        #expect(!scroll.following)
        scroll.jumpToPlaying(nil)
        #expect(scroll.following)
    }

    @Test func aWheelEventIsALiveScroll() async throws {
        let (window, scroll) = try host(Self.longText, player: Self.playing)
        defer { window.close() }
        let wheel = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0))
        scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        for _ in 0..<200 where scroll.following { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!scroll.following)
    }

    private static func key(_ code: UInt16, _ character: Int, in window: NSWindow) throws -> NSEvent {
        let text = String(try #require(UnicodeScalar(character)))
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
    }

    /// Page Down pages from the reading text and from a focused control; both stop following.
    @Test func pageDownWhilePlayingStopsFollowing() throws {
        let (window, scroll) = try host(Self.longText, player: Self.playing)
        defer { window.close() }
        let event = try Self.key(121, NSPageDownFunctionKey, in: window)
        window.makeFirstResponder(scroll.reading)
        scroll.reading.keyDown(with: event)
        #expect(!scroll.following)
        #expect(!scroll.jumpButton.isHidden)
        scroll.jumpToPlaying(nil)
        #expect(scroll.following)
        scroll.keyDown(with: event)
        #expect(!scroll.following)
    }

    /// Any seek, from the contour or the Controls menu, follows again.
    @Test func aSeekWhilePlayingFollowsAgain() throws {
        let (window, scroll) = try host(Self.longText, player: Self.playing)
        defer { window.close() }
        scroll.userScrolled()
        #expect(!scroll.following)
        scroll.update(state: state(text: Self.longText, player: Self.playing), actions: DictationsActions())
        #expect(!scroll.following)
        var sought = Self.playing
        sought.seeks = 1
        scroll.update(state: state(text: Self.longText, player: sought), actions: DictationsActions())
        #expect(scroll.following)
        #expect(scroll.jumpButton.isHidden)
    }

    /// One scroll per target: frames during the animation and at the end of the document start no new one.
    @Test func followingStartsOneScrollPerTarget() async throws {
        PlayerMotion.override = false
        defer { PlayerMotion.override = nil }
        let source = FakePlaybackSource()
        let text = Self.longText as NSString
        var actions = DictationsActions()
        actions.playbackSource = { source }
        var player = Self.playing
        player.timed = true
        let (window, scroll) = try host(Self.longText, player: player, actions: actions)
        defer { window.close() }
        let first = scroll.followScrolls
        let word = text.range(of: "Line 70 ")
        source.highlight = ReadingHighlight(playedUpperBound: NSMaxRange(word), current: word)
        for _ in 0..<5 { scroll.follow(6) }
        #expect(scroll.followScrolls == first + 1)
        // The last line cannot sit a third of the way down: the scroll stops at the end and is not asked for again.
        let last = text.range(of: "Line 120 ")
        source.highlight = ReadingHighlight(playedUpperBound: NSMaxRange(last), current: last)
        for _ in 0..<5 { scroll.follow(12) }
        #expect(scroll.followScrolls <= first + 2)
        try await Task.sleep(for: .milliseconds(400))
        let settled = scroll.followScrolls
        for _ in 0..<5 { scroll.follow(12) }
        #expect(scroll.followScrolls <= settled + 1)
        // A user scroll stops one in flight.
        source.highlight = ReadingHighlight(playedUpperBound: 4, current: NSRange(location: 0, length: 4))
        scroll.follow(0)
        scroll.userScrolled()
        let stopped = scroll.followScrolls
        scroll.follow(0)
        #expect(scroll.followScrolls == stopped)
    }

    /// A detail opened paused at a remembered position gets one position, before its first layout and with no display
    /// link after it: the current word still has its fill, and its underline under Increase Contrast.
    @Test func aDetailOpenedPausedShowsItsCurrentWord() throws {
        PlayerMotion.contrastOverride = true
        defer { PlayerMotion.contrastOverride = nil }
        let source = FakePlaybackSource()
        let range = NSRange(location: 5, length: 3)
        source.highlight = ReadingHighlight(playedUpperBound: 8, current: range)
        var actions = DictationsActions()
        actions.playbackSource = { source }
        let player = TranscriptPlayerState(id: "a", duration: 12, isEngaged: true, timed: true)
        // As SwiftUI makes a pushed detail: updated first, in the window after.
        let scroll = DictationDetailScrollView()
        scroll.update(state: state(text: "Send the report today", player: player), actions: actions)
        #expect(scroll.reading.currentFill.superlayer != nil)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        let reading = scroll.reading
        let word = try #require(reading.rect(ofTextRange: range))
        for layer in [reading.currentFill, reading.contrastUnderline] {
            #expect(layer.superlayer === reading.layer)
            #expect(!layer.isHidden)
        }
        #expect(abs(reading.currentFill.frame.minX - (word.minX - 2)) < 0.5)
    }

    /// The fill's layer colors follow an appearance change while paused on a word.
    @Test func theFillFollowsTheAppearance() throws {
        let reading = Self.reading("Send the report today")
        reading.appearance = NSAppearance(named: .aqua)
        reading.apply(ReadingHighlight(playedUpperBound: 4, current: NSRange(location: 0, length: 4)), rate: 1)
        let light = try #require(reading.currentFill.backgroundColor)
        reading.appearance = NSAppearance(named: .darkAqua)
        reading.viewDidChangeEffectiveAppearance()
        #expect(reading.currentFill.backgroundColor != light)
    }

    /// A range aligned to a longer, earlier text lights nothing past the end of the new one.
    @Test func aStaleRangePastTheEndHasNoCurrentWord() {
        let reading = Self.reading("Short")
        reading.apply(ReadingHighlight(playedUpperBound: 40, current: NSRange(location: 30, length: 10)), rate: 1)
        #expect(reading.currentRange == nil)
        #expect(reading.currentFill.isHidden)
    }

    /// Without audio Space is not the player's, and the last recording's state is gone.
    @Test func withoutAudioSpaceIsNotThePlayers() throws {
        let (window, scroll) = try host(Self.longText, player: Self.playing)
        defer { window.close() }
        #expect(scroll.reading.togglePlay != nil)
        scroll.update(state: state(text: Self.longText, player: nil), actions: DictationsActions())
        #expect(scroll.reading.togglePlay == nil)
        #expect(scroll.playerView.state == nil)
        #expect(!scroll.playerView.isClockRunning)
    }

    @Test func spaceInTheReadingTextPlaysOrPauses() throws {
        let (window, scroll) = try host(Self.longText, player: TranscriptPlayerState(id: "a", duration: 12))
        defer { window.close() }
        var toggles = 0
        scroll.reading.togglePlay = { toggles += 1 }
        let space = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        scroll.reading.keyDown(with: space)
        #expect(toggles == 1)
    }
}
