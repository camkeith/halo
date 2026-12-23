import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The player row (add-transcript-player D10, D11, D14, D16).
@Suite @MainActor struct TranscriptPlayerViewTests {
    func makeView(_ state: TranscriptPlayerState, source: FakePlaybackSource = FakePlaybackSource())
        -> (TranscriptPlayerView, FakePlaybackSource)
    {
        let view = TranscriptPlayerView(frame: NSRect(x: 0, y: 0, width: 600, height: TranscriptPlayerView.height))
        view.source = source
        view.update(state: state)
        view.layoutSubtreeIfNeeded()
        return (view, source)
    }

    @Test func positionAndAccessibilityValuesFollowTheSource() {
        let source = FakePlaybackSource()
        source.playbackPosition = 4.4
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 12), source: source)
        #expect(view.positionField.stringValue == "0:04 / 0:12")
        #expect(view.playButton.accessibilityValue() as? String == "4 seconds of 12")
        #expect(view.playButton.accessibilityLabel() == "Play dictation")
        #expect(view.waveform.accessibilityValue() as? String == "4 seconds of 12")
        #expect(view.waveform.accessibilityRole() == .slider)
        #expect(view.speedChip.accessibilityLabel() == "Playback speed")
        #expect(view.speedChip.accessibilityValue() as? String == "1x")
        view.update(state: TranscriptPlayerState(id: "a", duration: 12, isPlaying: true, speedNotch: 4))
        #expect(view.playButton.accessibilityLabel() == "Pause dictation")
        #expect(view.speedChip.accessibilityValue() as? String == "1.5x")
    }

    /// The SwiftUI row reports each position, so a meeting's transcript can follow (add-meeting-replay).
    @Test func theSwiftUIRowReportsItsPosition() throws {
        let source = FakePlaybackSource()
        source.playbackPosition = 3
        var frames: [Double] = []
        let host = NSHostingView(
            rootView: TranscriptPlayerRow(
                state: TranscriptPlayerState(id: "a", duration: 12), actions: TranscriptPlayerActions(), source: source,
                onFrame: { frames.append($0) }))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 80)
        host.layoutSubtreeIfNeeded()
        #expect(frames.last == 3)
        func player(in view: NSView) -> TranscriptPlayerView? {
            (view as? TranscriptPlayerView) ?? view.subviews.lazy.compactMap(player).first
        }
        source.playbackPosition = 4
        try #require(player(in: host)).refreshPosition()
        #expect(frames.last == 4)
    }

    @Test func theClockRunsOnlyWhilePlaying() {
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 12))
        #expect(!view.isClockRunning)
        // Not in a window: not visible, so nothing runs even while playing.
        view.update(state: TranscriptPlayerState(id: "a", duration: 12, isPlaying: true))
        #expect(!view.isClockRunning)
    }

    @Test func theRowHeightIsFixedWhileLoadingAndReady() {
        let (view, _) = makeView(TranscriptPlayerState(id: "a", availability: .loading, duration: 12))
        let loading = view.intrinsicContentSize.height
        view.update(state: TranscriptPlayerState(id: "a", duration: 12))
        #expect(view.intrinsicContentSize.height == loading)
        #expect(loading == WaveformView.contourHeight + WaveformView.rulerHeight)
    }

    @Test func aLoadedDurationUpdatesThePositionLabelAtTheSameSecond() {
        let (view, source) = makeView(TranscriptPlayerState(id: "a", availability: .loading, duration: 0))
        view.update(state: TranscriptPlayerState(id: "a", duration: 3_924))
        #expect(view.positionField.stringValue == "0:00 / 1:05:24")
        #expect(view.playButton.accessibilityValue() as? String == "0 seconds of 3924")
        withExtendedLifetime(source) {}
    }

    @Test func meetingLanesShareThePlayheadAndAnAbsentTrackDrawsAFlatLine() throws {
        let source = FakePlaybackSource()
        source.playbackPosition = 4
        source.levels = [0.2, 0.8]
        let state = TranscriptPlayerState(id: "meeting", duration: 8, isEngaged: true, meetingTracks: true)
        let (view, retainedSource) = makeView(state, source: source)
        let wave = view.waveform
        let upper = try #require(wave.unplayedLayer.path).boundingBoxOfPath
        let lower = try #require(wave.secondaryUnplayedLayer.path).boundingBoxOfPath
        #expect(view.intrinsicContentSize.height == TranscriptPlayerView.meetingHeight)
        #expect(upper.maxY <= WaveformView.meetingLaneHeight)
        #expect(lower.minY >= WaveformView.meetingLaneHeight)
        #expect(lower.height == 1)
        #expect(wave.playedMask.frame.width == wave.bounds.width / 2)
        #expect(wave.secondaryPlayedMask.frame == wave.playedMask.frame)
        withExtendedLifetime(retainedSource) {}
    }

    @Test func theContourIsDrawnFromTheSourceAndDrawsInOnce() {
        PlayerMotion.override = false
        defer { PlayerMotion.override = nil }
        let source = FakePlaybackSource()
        source.levels = [0.2, 0.8]
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 12), source: source)
        #expect(view.waveform.unplayedLayer.path?.isEmpty == false)
        #expect(view.waveform.contentLayer.mask?.animation(forKey: "drawIn") != nil)
        view.waveform.contentLayer.mask = nil
        view.update(state: TranscriptPlayerState(id: "a", duration: 12, version: 1))
        view.layoutSubtreeIfNeeded()
        #expect(view.waveform.contentLayer.mask == nil)
    }

    @Test func reduceMotionFadesInsteadOfSweeping() {
        PlayerMotion.override = true
        defer { PlayerMotion.override = nil }
        let source = FakePlaybackSource()
        source.levels = [0.5]
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 12), source: source)
        #expect(view.waveform.contentLayer.mask == nil)
        #expect(view.waveform.contentLayer.animation(forKey: "drawIn") != nil)
    }

    @Test func hoverNamesTheTimeAndWords() {
        // The view holds its source weakly; the app's model owns the player.
        let source = FakePlaybackSource()
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 10), source: source)
        let width = view.waveform.bounds.width
        let hover = withExtendedLifetime(source) { view.waveform.hoverText(at: CGPoint(x: width / 2, y: 10)) }
        #expect(hover.text == "0:05 \u{00B7} send the report")
        #expect(!hover.isChapter)
    }

    @Test func noSegmentsDrawOneBaselineAndThreeSegmentsDrawBandsWithGaps() throws {
        let (plain, _) = makeView(TranscriptPlayerState(id: "a", duration: 30))
        #expect(plain.waveform.bandLayer.path?.isEmpty ?? true)
        let segments = [
            PlayerSegment(start: 0, end: 10, title: "Budget"), PlayerSegment(start: 10, end: 20, title: "Hiring"),
            PlayerSegment(start: 20, end: 30, title: "Launch"),
        ]
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 30, segments: segments))
        let path = try #require(view.waveform.bandLayer.path)
        var subpaths = 0
        path.applyWithBlock { element in
            if element.pointee.type == .moveToPoint { subpaths += 1 }
        }
        #expect(subpaths == 3)
        let width = view.waveform.bounds.width
        let point = CGPoint(x: width * 0.5, y: WaveformView.contourHeight + 2)
        #expect(view.waveform.segment(at: point) == 1)
        #expect(view.waveform.hoverText(at: point).text == "Hiring \u{00B7} 0:10 to 0:20")
        let children = view.waveform.accessibilityChildren() ?? []
        #expect(children.count == 3)
        #expect(
            (children.first as? NSAccessibilityElement)?.accessibilityLabel() == "Chapter 1 of 3, Budget, 0:00 to 0:10")
    }

    @Test func aSpokenChapterTitleIsSFProAndATopicIsNewYork() {
        let segments = [
            PlayerSegment(start: 0, end: 10, title: "Budget"),
            PlayerSegment(start: 10, end: 20, title: "so where were we", isSpoken: true),
        ]
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 20, segments: segments))
        let width = view.waveform.bounds.width
        let topic = CGPoint(x: width * 0.25, y: WaveformView.contourHeight + 2)
        let spoken = CGPoint(x: width * 0.75, y: WaveformView.contourHeight + 2)
        #expect(view.waveform.hoverText(at: topic).isChapter && !view.waveform.hoverText(at: topic).isSpoken)
        #expect(view.waveform.hoverText(at: spoken).isSpoken)
        #expect(view.waveform.hoverText(at: CGPoint(x: width / 2, y: 10)).isSpoken == false)

        view.waveform.showHover(at: topic)
        let serif = view.waveform.hoverLabel.font?.fontDescriptor.symbolicTraits.contains(.classModernSerifs) ?? false
        let topicFamily = view.waveform.hoverLabel.font?.familyName
        view.waveform.showHover(at: spoken)
        let spokenFamily = view.waveform.hoverLabel.font?.familyName
        #expect(spokenFamily == NSFont.systemFont(ofSize: 12).familyName)
        #expect(topicFamily != spokenFamily || serif)
        #expect(PlayerSegment(start: 0, end: 1, title: "A").isSpoken == false)
        view.waveform.showChapterHover(at: 15)
        #expect(view.waveform.hoverLabel.font?.familyName == spokenFamily && !view.waveform.hoverLabel.isHidden)
    }

    /// A 6 pt tick 3 pt before its label read as an apostrophe ("'0:05"), so a labelled tick runs beside all of it.
    @Test func aLabelledTickRunsBesideItsWholeLabel() throws {
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 12))
        let waveform = view.waveform
        waveform.layoutSubtreeIfNeeded()
        let path = try #require(waveform.rulerLayer.path)
        let label = try #require(allLayers(waveform.contentLayer).compactMap { $0 as? CATextLayer }.first)
        #expect(path.contains(CGPoint(x: 0.25, y: label.frame.maxY - 1)))
        #expect(!path.contains(CGPoint(x: waveform.bounds.width / 2, y: label.frame.maxY - 1)), "no label there")
    }

    /// The last label can sit 24 pt from the end. No tick ever crosses a label's digits.
    @Test(arguments: ["0:35", "1:05:00"]) func noTickCrossesALabel(label: String) throws {
        let source = FakePlaybackSource()
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 12), source: source)
        let waveform = view.waveform
        let at = Double(waveform.bounds.width) - 24
        source.ticks = [PlayerTick(x: at, isMajor: true, label: label)]
        view.update(state: TranscriptPlayerState(id: "a", duration: 13))
        waveform.needsLayout = true
        view.layoutSubtreeIfNeeded()
        waveform.layoutSubtreeIfNeeded()
        let text = try #require(allLayers(waveform.contentLayer).compactMap { $0 as? CATextLayer }.last)
        let path = try #require(waveform.rulerLayer.path)
        let crosses = path.contains(CGPoint(x: at, y: text.frame.maxY - 1))
        #expect(crosses == (text.frame.minX > at), "label at \(text.frame.minX), tick at \(at)")
    }

    /// The read-out stands in the 24 pt between the header and the wave, clear of the header's last line.
    @Test func theHoverReadOutClearsTheLineAboveIt() {
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 12))
        view.waveform.showHover(at: CGPoint(x: 100, y: 10))
        let frame = view.waveform.hoverLabel.frame
        #expect(frame.maxY <= 0 && frame.minY >= 1 - HaloTokens.Spacing.xl2, "\(frame)")
    }

    @Test func aClickOnABandSeeksToItsStart() {
        var seeks: [Double] = []
        let segments = [PlayerSegment(start: 0, end: 10, title: "A"), PlayerSegment(start: 10, end: 20, title: "B")]
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 20, segments: segments))
        view.waveform.seek = { seeks.append($0) }
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let x = view.waveform.frame.minX + view.waveform.bounds.width * 0.75
        let location = view.convert(CGPoint(x: x, y: WaveformView.contourHeight + 2), to: nil)
        let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        view.waveform.mouseDown(with: event)
        #expect(seeks == [10])
    }

    @Test func marksAreAnnouncedByKindAndTime() {
        let marks = [PlayerMark(time: 850, kind: .decision), PlayerMark(time: 900, kind: .actionItem)]
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 1_000, marks: marks))
        let labels = (view.waveform.accessibilityChildren() ?? []).compactMap {
            ($0 as? NSAccessibilityElement)?.accessibilityLabel()
        }
        #expect(labels == ["Decision at 14:10", "Action item at 15:00"])
    }

    @Test func arrowKeysSkipFiveSecondsAndAccessibilityStepsToo() {
        var seeks: [Double] = []
        let source = FakePlaybackSource()
        source.playbackPosition = 10
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 30), source: source)
        view.waveform.seek = { seeks.append($0) }
        _ = view.waveform.accessibilityPerformIncrement()
        _ = view.waveform.accessibilityPerformDecrement()
        #expect(seeks == [15, 5])
    }

    private static func arrow(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    @Test func optionArrowsMoveByWordAndDoNothingUntimed() {
        var seeks: [Double] = []
        let source = FakePlaybackSource()
        source.playbackPosition = 0.5
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 30), source: source)
        view.waveform.seek = { seeks.append($0) }
        view.waveform.keyDown(with: Self.arrow(123, .option))
        view.waveform.keyDown(with: Self.arrow(124, .option))
        #expect(seeks == [0, 1])
        view.waveform.keyDown(with: Self.arrow(124))
        #expect(seeks == [0, 1, 5.5])
        source.wordStarts = nil
        view.waveform.keyDown(with: Self.arrow(124, .option))
        #expect(seeks.count == 3)
    }

    /// At the end of playback the tint that was there fades out on a copy; under Reduce Motion it goes at once.
    @Test(arguments: [false, true]) func theTintFadesOutAtTheEnd(reduceMotion: Bool) throws {
        PlayerMotion.override = reduceMotion
        defer { PlayerMotion.override = nil }
        let source = FakePlaybackSource()
        source.levels = [0.5]
        source.playbackPosition = 9
        let (view, _) = makeView(TranscriptPlayerState(id: "a", duration: 10, isEngaged: true), source: source)
        let played = view.waveform.playedMask.frame.width
        #expect(played > 0)
        source.playbackPosition = 0
        view.update(state: TranscriptPlayerState(id: "a", duration: 10))
        #expect(view.waveform.playedMask.frame.width == 0)
        let fading = (view.waveform.contentLayer.sublayers ?? []).filter { $0.name == WaveformView.fadingName }
        #expect(fading.count == (reduceMotion ? 0 : 1))
        if let copy = fading.first {
            #expect(copy.mask?.frame.width == played)
            #expect(copy.animation(forKey: "disengage") != nil)
        }
    }

    /// Chapters and marks are buttons that seek when VoiceOver presses them, each with a frame on screen.
    @Test func chaptersAndMarksSeekWhenPressed() throws {
        var seeks: [Double] = []
        let segments = [PlayerSegment(start: 0, end: 10, title: "A"), PlayerSegment(start: 10, end: 20, title: "B")]
        let (view, _) = makeView(
            TranscriptPlayerState(
                id: "a", duration: 20, segments: segments, marks: [PlayerMark(time: 14, kind: .decision)]))
        view.waveform.seek = { seeks.append($0) }
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let children = try #require(view.waveform.accessibilityChildren() as? [NSAccessibilityElement])
        for child in children {
            #expect(child.accessibilityPerformPress())
            #expect(child.accessibilityFrame().width > 0)
        }
        #expect(seeks == [0, 10, 14])
    }

    @Test func noLayerUsesGold() {
        let source = FakePlaybackSource()
        source.levels = [0.5]
        let segments = [PlayerSegment(start: 0, end: 5, title: "A"), PlayerSegment(start: 5, end: 10, title: "B")]
        let (view, _) = makeView(
            TranscriptPlayerState(
                id: "a", duration: 10, isEngaged: true, segments: segments,
                marks: [PlayerMark(time: 2, kind: .decision)]), source: source)
        let golds = [HaloTokens.Color.goldInk, HaloTokens.Color.goldWash]
        for appearance in [NSAppearance(named: .aqua)!, NSAppearance(named: .darkAqua)!] {
            view.appearance = appearance
            view.layoutSubtreeIfNeeded()
            view.waveform.viewDidChangeEffectiveAppearance()
            var forbidden: [CGColor] = []
            appearance.performAsCurrentDrawingAppearance {
                forbidden = golds.map { $0.nsColor.cgColor }
            }
            for layer in allLayers(view.layer ?? view.waveform.layer!) {
                let colors = [layer.backgroundColor, (layer as? CAShapeLayer)?.fillColor].compactMap { $0 }
                for color in colors { #expect(!forbidden.contains(color)) }
            }
        }
    }
}

@Suite struct PlayerSymbolsTests {
    @Test func oneSymbolPerConcept() {
        #expect(Set(PlayerSymbols.all).count == PlayerSymbols.all.count)
        for name in PlayerSymbols.all {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil)
        }
    }

    @Test func timesAreElapsedNeverClockTimes() {
        #expect(PlayerTime.elapsed(7) == "0:07")
        #expect(PlayerTime.elapsed(3_725) == "1:02:05")
        #expect(PlayerTime.position(4.6, of: 12) == "0:04 / 0:12")
        #expect(TranscriptPlayerState.spokenPosition(4.9, of: 12) == "4 seconds of 12")
    }

    @Test func thePlayTooltipExplainsWordClicks() {
        #expect(TranscriptPlayerState(id: "a", duration: 3).playTooltip == "Play (Space)")
        #expect(TranscriptPlayerState(id: "a", duration: 3, timed: true).playTooltip.contains("Click any word"))
        #expect(TranscriptPlayerState(id: "a", duration: 3, armedFromWord: true).playTooltip.contains("you clicked"))
    }
}
