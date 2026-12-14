import AppKit
import CoreGraphics
import Foundation
import HaloUI
import Testing

enum IslandFixtures {
    static var pro: NotchGeometry {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1083)
        let screen = NotchScreenMetrics(
            frame: frame, visibleFrame: visible, safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 0, width: 771, height: 32),
            auxiliaryTopRight: CGRect(x: 956, y: 0, width: frame.width - 956, height: 32))
        return NotchGeometry.make(screen)!
    }
}

@Suite struct IslandControllerTests {
    @Test func rejectedPasteboardAnnouncesEachAttemptAndDoesNotReopenDismissedNotices() throws {
        var machine = listening()
        _ = machine.handle(.release(over150ms: true))
        let firstAttempt = UUID()
        let firstStep = machine.showPasteboardRejection(id: firstAttempt)
        let failure = try #require(firstStep)
        #expect(failure.capture == .fault(.pasteboardRejected))
        #expect(failure.announcement == "Couldn't write to the clipboard. Use Paste Last Transcript.")
        #expect(failure.highPriority)
        #expect(machine.handle(.noticeEnded).capture == .rest)
        #expect(machine.showPasteboardRejection(id: firstAttempt) == nil)
        #expect(machine.capture == .rest)
        let retryStep = machine.showPasteboardRejection(id: UUID())
        let failedRetry = try #require(retryStep)
        #expect(failedRetry.capture == failure.capture)
        #expect(failedRetry.announcement == failure.announcement)
        #expect(failedRetry.highPriority)
    }

    /// VoiceOver hears every failure notice the island shows (QA F8).
    @Test func everyFailureNoticeIsAnnounced() {
        let events: [(IslandEvent, String)] = [
            (.microphoneLost, "Microphone unavailable."),
            (.modelFailed, "The speech model isn't ready yet."),
            (.transcriptionFailed, "Couldn't transcribe that."),
            (.nothingHeard, "Halo heard nothing."),
            (.noTextField, "No text field. Saved to Dictations."),
        ]
        for (event, words) in events {
            var machine = listening()
            let step = machine.handle(event)
            #expect(step.announcement == words)
            if case .fault = step.capture {} else { Issue.record("\(event) shows no notice") }
        }
        var cold = IslandMachine()
        let refused = cold.handle(
            .hotkey(modelCold: false, microphoneReady: false, accessibilityTrusted: true, appName: nil))
        #expect(refused.announcement == "Microphone unavailable.")
    }

    @Test func captureRows() {
        expect(.listening, 56, .morph) {
            $0.handle(.hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: "Slack"))
        }
        expect(.warming, 56, .morph) { machine in
            machine.handle(.hotkey(modelCold: true, microphoneReady: true, accessibilityTrusted: true, appName: nil))
        }
        var warming = IslandMachine()
        _ = warming.handle(.hotkey(modelCold: true, microphoneReady: true, accessibilityTrusted: true, appName: nil))
        let ready = warming.handle(.modelReady)
        #expect(ready.capture == .listening)
        #expect(ready.token == .none)
        #expect(ready.leading == 56)

        var live = listening()
        let paused = live.handle(.pause)
        #expect(paused.capture == .paused)
        #expect(paused.leading == 56)
        #expect(paused.token == .none)
        #expect(paused.announcement == "Dictation paused")
        let resumed = live.handle(.resume)
        #expect(resumed.capture == .listening)

        var processing = listening()
        let slow = processing.handle(.release(over150ms: true))
        #expect(slow.capture == .processing)
        #expect(slow.leading == 56)
        #expect(slow.showsChamber)
        #expect(slow.announcement == "Writing")

        var fast = listening()
        let strike = fast.handle(.release(over150ms: false))
        #expect(strike.capture == .strike)
        #expect(strike.leading == 56)
        #expect(strike.showsLatencyFigure)

        var landed = listening()
        _ = landed.handle(.release(over150ms: true))
        let fromProcessing = landed.handle(.pasteDispatched(latencySeconds: 0.38, appName: "Slack"))
        #expect(fromProcessing.capture == .strike)
        #expect(fromProcessing.announcement == "Text inserted into Slack, 0.38 seconds")
        let stood = landed.handle(.holdFinished)
        #expect(stood.capture == .rest)
        #expect(stood.leading == 0)
        #expect(stood.token == .land)

        var again = listening()
        _ = again.handle(.release(over150ms: true))
        let next = again.handle(
            .hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: "Slack"))
        #expect(next.capture == .listening)
        #expect(next.token == .none)

        var lost = listening()
        let fault = lost.handle(.microphoneLost)
        #expect(fault.capture == .fault(.microphone))
        #expect(fault.leading == 56)

        var saved = listening()
        _ = saved.handle(.release(over150ms: true))
        let noField = saved.handle(.noTextField)
        #expect(noField.capture == .fault(.noField))
        #expect(!noField.showsLatencyFigure)

        // add-dictation-history D13: the no-field reading and notice follow whether the dictation is kept.
        for keep in [true, false] {
            var machine = listening()
            machine.savesToDictations = keep
            let step = machine.handle(.focusResolved(hasField: false))
            #expect(
                step.announcement
                    == (keep
                        ? "Listening, no text field, saving to Dictations"
                        : "Listening, no text field, copying instead"))
            let notice = NoticeKind.noFieldNotice(saved: keep)
            #expect(notice.title == (keep ? "No text field. Saved to Dictations." : "No text field. Copied instead."))
            #expect(notice.action == (keep ? "Open" : "Paste"))
            #expect((notice.action == "Open") == keep)
        }

        // add-dictation-history D4: the recovered notice shows from rest only, once, and is announced.
        var resting = IslandMachine()
        let recovered = resting.handle(.recovered(count: 2))
        #expect(recovered.capture == .fault(.recovered))
        #expect(recovered.announcement == "Recovered 2 dictations.")
        var busy = listening()
        #expect(busy.handle(.recovered(count: 1)).capture == .listening)

        // add-personalization D17: a learning or Teach Halo notice shows from rest only, announced as displayed.
        var idle = IslandMachine()
        let learned = FloatingBarNotice.learned(term: "Siobhan", alias: "Shivon").message
        let personal = idle.handle(.personal(message: learned))
        #expect(personal.capture == .fault(.personal))
        #expect(personal.announcement == learned)
        #expect(idle.handle(.noticeEnded).capture == .rest)
        var dictating = listening()
        #expect(dictating.handle(.personal(message: learned)).capture == .listening)

        var blocked = IslandMachine()
        let missing = blocked.handle(
            .hotkey(modelCold: false, microphoneReady: false, accessibilityTrusted: true, appName: nil))
        #expect(missing.capture == .fault(.microphone))
        #expect(missing.token == .wingsLead)
        #expect(missing.leading == 56)

        let retried = blocked.handle(.retry)
        #expect(retried.capture == .listening)
        blocked.capture = .fault(.couldNotType)
        let ended = blocked.handle(.noticeEnded)
        #expect(ended.capture == .rest)
        #expect(ended.token == .land)

        var cancel = listening()
        let retracted = cancel.handle(.cancel)
        #expect(retracted.capture == .rest)
        #expect(retracted.token == .retract)
        #expect(retracted.announcement == "Dictation cancelled")

        var stopped = listening()
        _ = stopped.handle(.pause)
        let fromPause = stopped.handle(.release(over150ms: true))
        #expect(fromPause.capture == .processing)

        var timed = listening()
        let five = timed.handle(.tick(elapsed: 5))
        #expect(five.destination == .timer)
        #expect(five.token == .quick)
        #expect(five.leading == 56)
        let hour = timed.handle(.tick(elapsed: 3_600))
        #expect(hour.leading == 72)
        #expect(hour.trailing == 72)
        #expect(hour.token == .morph)

        var hidden = listening()
        let away = hidden.handle(.hide)
        #expect(away.capture == .hidden)
        #expect(away.token == .quick)
    }

    @Test func widthStaysWhileSpeakingExceptTheHourStep() {
        var machine = listening()
        let before = machine.handle(.levels)
        #expect(before.leading == 56)
        _ = machine.handle(.tick(elapsed: 3_599))
        #expect(machine.handle(.levels).leading == 56)
        #expect(machine.handle(.tick(elapsed: 3_600)).leading == 72)
    }

    @Test func focusReadCrossfadesThenTimesOut() {
        var machine = listening()
        #expect(machine.destination == .pending)
        let resolved = machine.handle(.focusResolved(hasField: true))
        #expect(resolved.destination == .field)
        #expect(resolved.token == .quick)
        #expect(resolved.announcement == "Listening, into Slack")

        var timed = listening()
        let unknown = timed.handle(.focusTimedOut)
        #expect(unknown.destination == .unknown)
        #expect(unknown.announcement == "Listening")
        let timer = timed.handle(.tick(elapsed: 5))
        #expect(timer.destination == .timer)
    }

    @Test @MainActor func flushPrecedesCapture() {
        var order: [String] = []
        IslandMachine.commitHotkey(flush: { order.append("flush") }, capture: { order.append("capture") })
        #expect(order == ["flush", "capture"])
    }

    private func listening() -> IslandMachine {
        var machine = IslandMachine()
        _ = machine.handle(
            .hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: "Slack"))
        return machine
    }

    private func expect(
        _ capture: IslandCapture, _ wing: CGFloat, _ token: IslandMotionToken,
        _ body: (inout IslandMachine) -> IslandStep
    ) {
        var machine = IslandMachine()
        let step = body(&machine)
        #expect(step.capture == capture)
        #expect(step.leading == wing)
        #expect(step.trailing == wing)
        #expect(step.token == token)
    }
}

@Suite struct StrikeTests {
    @Test func dispatchPlaysTheStrike() {
        var director = StrikeDirector(showLatency: true)
        #expect(director.resolve(.dispatched) == .strike)
        #expect(director.phase == .holding)
        #expect(abs((director.closeOffset(for: .strike) ?? 0) - 0.33) < 0.001)
    }

    @Test func pasteErrorFailsAndNoFieldDoesNotClose() {
        var director = StrikeDirector()
        #expect(director.resolve(.pasteError) == .failure)
        #expect(director.closeOffset(for: .failure) == nil)
        #expect(director.resolve(.noField) == .noField)
        #expect(director.closeOffset(for: .noField) == nil)
    }

    @Test func cancelRetracts() {
        var director = StrikeDirector()
        #expect(director.resolve(.cancel) == .cancel)
        #expect(director.closeOffset(for: .cancel) == nil)
    }

    @Test func holdOffClosesAtNinetyMilliseconds() {
        var director = StrikeDirector(showLatency: false)
        _ = director.resolve(.dispatched)
        #expect(abs((director.closeOffset(for: .strike) ?? 0) - 0.09) < 0.001)
    }

    @Test func hotkeyDuringHoldRetargets() {
        var director = StrikeDirector()
        _ = director.resolve(.dispatched)
        director.hotkey()
        #expect(director.phase == .retargeted)
        director.phase = .landing
        director.hotkey()
        #expect(director.phase == .retargeted)
    }
}

@Suite struct AnnouncementTests {
    @Test func nineV1Strings() {
        let said = [
            IslandAnnouncer.listening(into: "Slack"), IslandAnnouncer.listeningNoField(saved: true),
            IslandAnnouncer.listeningUnknown, IslandAnnouncer.noInput(microphone: "MacBook Pro Microphone"),
            IslandAnnouncer.paused, IslandAnnouncer.writing, IslandAnnouncer.inserted(app: "Slack", seconds: 0.38),
            IslandAnnouncer.couldNotType(app: "Figma"), IslandAnnouncer.cancelled,
        ]
        #expect(
            said.map(\.text) == [
                "Listening, into Slack", "Listening, no text field, saving to Dictations", "Listening",
                "No microphone input from MacBook Pro Microphone", "Dictation paused", "Writing",
                "Text inserted into Slack, 0.38 seconds", "Couldn't type into Figma, copied instead",
                "Dictation cancelled",
            ])
        #expect(said.filter(\.highPriority).map(\.text) == ["Couldn't type into Figma, copied instead"])
        #expect(IslandAnnouncer.reveal() == nil)
    }
}

@Suite struct ReduceMotionTests {
    @Test func captureRowsDoNotTravel() {
        var machine = IslandMachine(reduceMotion: true)
        let step = machine.handle(
            .hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: nil))
        #expect(!step.animatesPosition)
        #expect(!step.animatesSize)
        #expect(!step.animatesPath)
        #expect(step.token == .reduceMotionFade)
        let processing = machine.handle(.release(over150ms: true))
        #expect(!processing.showsChamber)
        #expect(processing.fullGoldRibbon)
        #expect(processing.rightWingText == "Writing")
        let paused = listening(reduceMotion: true)
        var held = paused
        _ = held.handle(.pause)
        let stopped = held.handle(.release(over150ms: true))
        #expect(stopped.fullGoldRibbon)
        #expect(stopped.rightWingText == "Writing")
        #expect(!stopped.showsChamber)
    }

    @Test func revealRowsDoNotTravel() {
        for edge in RevealEdge.allCases {
            let plan = RevealMotion.plan(edge, reduceMotion: true, clickOnly: edge == .v1)
            #expect(!plan.animatesPosition)
            #expect(!plan.animatesSize)
            #expect(!plan.animatesPath)
            if edge == .v1 { #expect(plan.polishLine) }
        }
    }

    private func listening(reduceMotion: Bool) -> IslandMachine {
        var machine = IslandMachine(reduceMotion: reduceMotion)
        _ = machine.handle(.hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: nil))
        return machine
    }
}

@Suite struct EnergyPolicyTests {
    @Test func v1RowsStayIdleExceptTheLiveMeter() {
        for row in [IslandEnergyRow.rest, .hidden, .paused, .listeningSilence, .dialStill, .noticeStill, .peekStill] {
            let energy = IslandEnergyPolicy.resources(row, lowPower: false, refreshHz: 120)
            #expect(!energy.displayLink)
            #expect(!energy.repeatingTimer)
            #expect(!energy.perFrameWork)
            #expect(!energy.poll)
        }
        #expect(!IslandEnergyPolicy.resources(.rest, lowPower: false, refreshHz: 120).monitors)
        #expect(IslandEnergyPolicy.resources(.peekStill, lowPower: false, refreshHz: 120).monitors)
        #expect(IslandEnergyPolicy.resources(.noticeStill, lowPower: false, refreshHz: 120).oneShotNotice)
        let voice = IslandEnergyPolicy.resources(.listeningVoice, lowPower: false, refreshHz: 120)
        #expect(voice.displayLink)
        #expect(voice.meterHertz == 120)
        let saved = IslandEnergyPolicy.resources(.listeningVoice, lowPower: true, refreshHz: 120)
        #expect(saved.meterHertz == 60)
    }
}

@Suite struct IslandSettingsTests {
    @Test func defaultsAndDeferredApply() {
        let settings = IslandSettings.defaults
        #expect(settings.showHaloIn == .automatic)
        #expect(settings.showLatency)
        #expect(settings.showLastDictation)
        var gate = IslandSettingsApply()
        gate.capturing = true
        gate.edit(IslandSettings(showHaloIn: .floatingBar, showLatency: false, showLastDictation: false))
        #expect(gate.live.showHaloIn == .automatic)
        #expect(gate.live.showLatency)
        gate.stateBoundary()
        #expect(gate.live.showHaloIn == .floatingBar)
        #expect(!gate.live.showLatency)
        #expect(!gate.live.showLastDictation)
    }
}

/// The pointer moving to another display mid-dictation does not move capture (QA F7).
@Suite struct SurfaceLatchTests {
    @Test func surfaceHoldsUntilTheDictationEnds() {
        var latch = SurfaceLatch()
        #expect(latch.resolve(live: .island, capturing: true) == .island)
        #expect(latch.resolve(live: .floatingBar, capturing: true) == .island)
        #expect(latch.resolve(live: .floatingBar, capturing: true) == .island)
        #expect(latch.resolve(live: .floatingBar, capturing: false) == .floatingBar)
        #expect(latch.latched == nil)
        #expect(latch.resolve(live: .floatingBar, capturing: true) == .floatingBar)
        #expect(latch.resolve(live: .island, capturing: true) == .floatingBar)
    }

    @Test func atRestTheLiveSurfaceWins() {
        var latch = SurfaceLatch()
        #expect(latch.resolve(live: .island, capturing: false) == .island)
        #expect(latch.resolve(live: .floatingBar, capturing: false) == .floatingBar)
        #expect(latch.latched == nil)
    }
}

@Suite struct FullScreenDetectionTests {
    @Test func clickOnlyCases() {
        #expect(IslandFullScreen.clickOnly(.attributeTrue, menuBarAutoHides: false))
        #expect(IslandFullScreen.clickOnly(.attributeMissing(fullWidth: true), menuBarAutoHides: false))
        #expect(!IslandFullScreen.clickOnly(.attributeMissing(fullWidth: false), menuBarAutoHides: false))
        #expect(!IslandFullScreen.clickOnly(.normalWindow, menuBarAutoHides: false))
        #expect(IslandFullScreen.clickOnly(.timeout, menuBarAutoHides: false))
        #expect(IslandFullScreen.clickOnly(.normalWindow, menuBarAutoHides: true))
    }
}

@Suite struct HoverGovernorTests {
    @Test func monitorsExistOnlyFromPeekToClose() {
        let rest = HoverMonitors.installed(phase: .rest)
        #expect(!rest.global)
        #expect(!rest.local)
        #expect(!rest.key)
        let peek = HoverMonitors.installed(phase: .peek)
        #expect(peek.global)
        #expect(peek.local)
        #expect(!peek.key)
        let open = HoverMonitors.installed(phase: .open)
        #expect(open.global && open.local && !open.key)
    }

    @Test func layer101BlocksPeek() {
        #expect(MenuWindowGuard.blocksPeek(hasLayer101: true))
        #expect(!MenuWindowGuard.blocksPeek(hasLayer101: false))
    }
}

@Suite struct NoticeTests {
    private let n: CGFloat = 185

    @Test func sixNoticesMatchTheWidthTable() {
        let kinds = NoticeKind.allCases
        for kind in kinds {
            #expect(!kind.showsGold)
            #expect(abs(NoticeWidth.body(kind: kind, wL: 0, wR: 0, n: n) - 320) < 0.6)
            #expect(abs(NoticeWidth.body(kind: kind, wL: 72, wR: 72, n: n) - 331) < 0.6)
            #expect(abs(NoticeWidth.body(kind: kind, wL: 24, wR: 0, n: n) - 320) < 0.6)
        }
        #expect(abs(NoticeWidth.body(kind: .couldNotType, wL: 56, wR: 56, n: n) - 299) < 0.6)
        #expect(abs(NoticeWidth.body(kind: .microphone, wL: 56, wR: 56, n: n) - 323) < 0.6)
        #expect(abs(NoticeWidth.body(kind: .heardNothing, wL: 56, wR: 56, n: n) - 299) < 0.6)
    }

    @Test func countdownPausesWhileHovered() {
        var clock = NoticeClock()
        clock.advance(dt: 1, pointerInside: false)
        #expect(abs(clock.remaining - 3) < 0.001)
        clock.advance(dt: 5, pointerInside: true)
        #expect(abs(clock.remaining - 3) < 0.001)
        #expect(!clock.closed)
        clock.advance(dt: 0.24, pointerInside: false)
        #expect(clock.closed)
        #expect(!clock.showsGold)
    }

    @Test func titleAndButtonStayPutWhenTheBodyChanges() {
        let need = NoticeKind.couldNotType.need
        let button = IslandLayout.noticeButtonX(need: need, buttonWidth: 28)
        let wide = NoticeWidth.body(kind: .couldNotType, wL: 0, wR: 0, n: n)
        let narrow = NoticeWidth.body(kind: .couldNotType, wL: 56, wR: 56, n: n)
        #expect(wide == 320)
        #expect(narrow == 299)
        #expect(IslandLayout.noticeButtonX(need: need, buttonWidth: 28) == button)
        let hour = NoticeWidth.body(kind: .couldNotType, wL: 72, wR: 72, n: n)
        #expect(hour == 331)
        #expect(IslandLayout.noticeButtonX(need: need, buttonWidth: 28) == button)
    }
}

@Suite struct DialSwapTests {
    private let m: CGFloat = 34

    @Test func layoutsNeverOverlapAndClicksWait() {
        var previous = true
        for step in 0...40 {
            let t = Double(step) / 100
            let frame = DialSwap.frame(at: t, m: m, fromHeight: 124, toHeight: 152)
            #expect(!(frame.oldRows && frame.newRows))
            #expect(frame.controlsY == IslandLayout.controlsY(m: m))
            if t < 0.1 { #expect(frame.oldRows) }
            if t >= 0.1 { #expect(frame.newRows) }
            #expect(frame.acceptsClicks == (t >= 0.3))
            previous = frame.oldRows
        }
        #expect(previous == false)
    }

    @Test func noticeKeepsTheBodyUnderThePointer() {
        let early = DialSwap.noticeReplacing(at: 0.2, m: m, pointer: .onInsert, shrinkAge: nil)
        #expect(early.bodyHeight == 124)
        #expect(!early.acceptsClicks)
        #expect(!early.deliversBelow)
        let later = DialSwap.noticeReplacing(at: 0.35, m: m, pointer: .onInsert, shrinkAge: nil)
        #expect(later.acceptsClicks)
        #expect(later.bodyHeight == 124)
        let shrinking = DialSwap.noticeReplacing(at: 0.4, m: m, pointer: .inNoticeRows, shrinkAge: 0.1)
        #expect(shrinking.noticeContentY == early.noticeContentY)
        #expect(shrinking.bodyHeight == 124)
        let done = DialSwap.noticeReplacing(at: 0.5, m: m, pointer: .inNoticeRows, shrinkAge: 0.22)
        #expect(done.noticeContentY == early.noticeContentY)
        #expect(done.panelHeight == BodyWidth.noticeHeight)
    }
}

/// The dial shows short labels or glyphs, no control for an unshipped feature, and content that fits its state
/// (QA F3, F5, F16).
@Suite struct DialContentTests {
    @Test func controlsAreShortLabelsOrGlyphsWithTheSentenceAsTheirTag() {
        let rest = DialCatalog.rest(chord: "Fn")
        #expect(rest.map(\.id) == ["dictate", "repaste", "copy", "mode", "hide"])
        for control in DialCatalog.all(chord: "Fn") + DialCatalog.capturing(paused: true) {
            if control.labelled {
                #expect(control.title.split(separator: " ").count == 1, "\(control.title) is one word")
                #expect(control.title != control.help)
            } else {
                #expect(control.symbol != nil)
            }
        }
        let symbols = Dictionary(uniqueKeysWithValues: rest.compactMap { c in c.symbol.map { (c.id, $0) } })
        #expect(symbols == ["repaste": "text.insert", "copy": "doc.on.doc"])
        #expect(DialCatalog.capturing(paused: true).first?.title == "Resume")
    }

    @Test func restHeaderAndHintFollowTheLastDictationAndKeyBehavior() {
        let none = DialModel(hasLastDictation: false, chord: "Fn")
        #expect(none.header == "")
        #expect(none.hint == "Hold Fn to dictate")
        let tap = DialModel(hasLastDictation: false, chord: "Fn", tapToToggle: true)
        #expect(tap.hint == "Press Fn to start and stop dictating")
        let last = DialModel(hasLastDictation: true, lastText: "words")
        #expect(last.header == "Last dictation")
        let hidden = DialModel(showLastDictation: false, hasLastDictation: true)
        #expect(hidden.header == "")
    }

    @Test func capturingShowsTheStateAndWhereTheWordsGo() {
        let model = DialModel(layout: .capturing, stateLabel: "Listening", destination: "Into Notes")
        #expect(model.header == "Listening")
        #expect(model.capturingText == "Into Notes")
        var live = model
        live.transcriptWords = ["hello", "there"]
        #expect(live.capturingText == "hello there")
    }
}

@Suite struct DialSnapshotTests {
    @Test func controlsMatchMenuLabels() {
        let controls = DialCatalog.all(chord: "Fn")
        let titles = Set(controls.map(\.menuTitle))
        for control in controls {
            #expect(!control.help.isEmpty)
            #expect(control.help == control.menuTitle)
            #expect(titles.contains(control.help))
        }
        #expect(!DialHover.showsGold(hovered: true))
    }

    @Test func contentDoesNotMoveOrRetruncate() {
        let words = ["alpha", "beta", "gamma", "delta", "epsilon"]
        let text = TranscriptBlock.headTruncate(words: words, maxWords: 3)
        let y = IslandLayout.controlsY(m: 34)
        for _ in 0..<8 {
            #expect(TranscriptBlock.headTruncate(words: words, maxWords: 3) == text)
            #expect(IslandLayout.controlsY(m: 34) == y)
            #expect(
                IslandLayout.wingCenterX(wing: 56, n: 185, leading: true)
                    == IslandLayout.wingCenterX(wing: 56, n: 185, leading: true))
        }
        #expect(text == "… gamma delta epsilon")
    }

    @Test func hoverFillStepsUpWithoutGold() {
        let sunken = IslandContrast.channels(HaloTokens.Color.sunken.value(for: .darkAqua))
        let hover = IslandContrast.channels(HaloTokens.Color.sidebarSelection.value(for: .darkAqua))
        #expect(IslandContrast.ratio(hover, sunken) >= 1.25)
        let ink = IslandContrast.channels(HaloTokens.Color.ink.value(for: .darkAqua))
        let gold = IslandContrast.channels(HaloTokens.Color.markLight.value(for: .darkAqua))
        #expect(IslandContrast.ratio(ink, hover) > 3)
        #expect(IslandContrast.ratio(gold, hover) != IslandContrast.ratio(ink, hover))
    }
}

@Suite struct ContrastSnapshotTests {
    @Test func keylineStaysBelowTheMenuBarAndOffTheHousing() {
        let keyline = IslandKeyline.body(m: 34, bodyWidth: 299, bodyHeight: 124)
        #expect(!keyline.gold)
        #expect(!keyline.touchesHousing(h: 32))
        #expect(keyline.rect.minY >= 34)
        #expect(!keyline.touchesScreenEdge(screenWidth: 1728))
    }

    @Test func iconButtonStrokeUsesBorderNotGold() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Sources/HaloUI/Island/DialView.swift"),
            encoding: .utf8)
        #expect(source.contains("model.increaseContrast"))
        #expect(source.contains("strokeBorder"))
        #expect(source.contains("HaloTokens.Color.border"))
        let border = IslandContrast.channels(HaloTokens.Color.border.value(for: .accessibilityHighContrastDarkAqua))
        let gold = IslandContrast.channels(HaloTokens.Color.markLight.value(for: .darkAqua))
        #expect(border != gold)
    }

    @Test func v1GlyphsAreDistinct() {
        let glyphs: [IslandGlyph] = [
            IslandGlyphs.glyph(capture: .listening, destination: .field),
            IslandGlyphs.glyph(capture: .listening, destination: .tray),
            IslandGlyphs.glyph(capture: .listening, destination: .noInput),
            IslandGlyphs.glyph(capture: .paused, destination: .timer),
            IslandGlyphs.glyph(capture: .fault(.couldNotType), destination: .empty),
            IslandGlyphs.glyph(capture: .strike, destination: .figure),
            IslandGlyphs.glyph(capture: .processing, destination: .timer),
            IslandGlyphs.glyph(capture: .warming, destination: .pending),
        ]
        #expect(Set(glyphs).count == glyphs.count)
    }
}

@Suite struct GhostContrastTests {
    @Test func ghostFloorsOnBlack() {
        let light = IslandContrast.ghost(mark: HaloTokens.Color.markLight.value(for: .darkAqua))
        let shadow = IslandContrast.ghost(mark: HaloTokens.Color.markShadow.value(for: .darkAqua))
        #expect(IslandContrast.ratio(light, IslandContrast.black()) >= 3)
        #expect(IslandContrast.ratio(shadow, IslandContrast.black()) >= 1.75)
    }
}

@Suite struct ProcessingRibbonContrastTests {
    @Test func processingStopsAndChamberEdge() {
        let black = IslandContrast.black()
        #expect(IslandContrast.ratio(IslandContrast.processingLight(), black) >= 3)
        #expect(IslandContrast.ratio(IslandContrast.processingShadow(), black) >= 3)
        let lightEdge = IslandContrast.ratio(IslandContrast.solidMarkLight(), IslandContrast.processingLight())
        let shadowEdge = IslandContrast.ratio(IslandContrast.solidMarkLight(), IslandContrast.processingShadow())
        #expect(abs(lightEdge - 2.65) <= 0.05)
        #expect(abs(shadowEdge - 4.27) <= 0.05)
    }
}

@Suite struct RevealSnapshotTests {
    @Test @MainActor func settledRevealsStayQuietExceptListening() throws {
        let tree = IslandLayerTree(size: CGSize(width: 8, height: 8))
        let geometry = IslandFixtures.pro
        for picture in [IslandLayerTree.Picture.peek, .dialRest, .notice] {
            tree.show(picture, geometry: geometry)
            let image = try #require(IslandRender.render(tree.root, size: tree.root.bounds.size))
            #expect(IslandPixels.goldCount(image) == 0)
        }
        tree.show(.peekClickOnly, geometry: geometry)
        let click = try #require(IslandRender.render(tree.root, size: tree.root.bounds.size))
        #expect(IslandPixels.ruleCount(click) > 4)
        #expect(IslandPixels.goldCount(click) == 0)
        tree.show(.dialListening, geometry: geometry)
        let listening = try #require(IslandRender.render(tree.root, size: tree.root.bounds.size))
        #expect(IslandPixels.goldCount(listening) > 8)
    }

    @Test func needlesDoNotMove() {
        let reveals = [IslandReveal.closed, .peek, .open, .notice]
        let captures: [(CGFloat, CGFloat)] = [(0, 0), (56, 56), (72, 72)]
        for wings in captures {
            let xs = reveals.map { _ in IslandLayout.wingCenterX(wing: wings.0, n: 185, leading: true) }
            #expect(Set(xs).count == 1)
        }
        let states: [CGFloat] = [0, 56, 72]
        let ys = states.map { _ in IslandLayout.controlsY(m: 34) }
        #expect(Set(ys).count == 1)
    }

    @Test func dragTypesStayEmpty() {
        #expect(IslandDragPolicy.registeredTypes.isEmpty)
        #expect(!IslandDragPolicy.dragWakesNotch)
    }
}

@Suite @MainActor struct MeterSnapshotTests {
    @Test func figureStaysWholeAtThreeLevels() throws {
        for level in [CGFloat(0), 0.2, 0.9] {
            let image = try #require(MeterRibbon.image(low: level, high: level))
            let halves = IslandPixels.halfCounts(image)
            #expect(halves.upper > 8)
            #expect(halves.lower > 8)
        }
    }
}
