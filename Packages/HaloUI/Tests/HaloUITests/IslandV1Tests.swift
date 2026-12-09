import AppKit
import CoreGraphics
import Foundation
import HaloUI
import Testing

@Suite struct IslandControllerTests {
    @Test func captureRows() {
        expect(.listening, 56, .morph) {
            $0.handle(.hotkey(modelCold: false, microphoneReady: true, appName: "Slack"))
        }
        expect(.warming, 56, .morph) { machine in
            machine.handle(.hotkey(modelCold: true, microphoneReady: true, appName: nil))
        }
        var warming = IslandMachine()
        _ = warming.handle(.hotkey(modelCold: true, microphoneReady: true, appName: nil))
        let warmed = warming.handle(.modelReady)
        #expect(warmed.capture == .listening)
        #expect(warmed.token == .none)
        #expect(warmed.leading == 56)

        var live = listening()
        let paused = live.handle(.pause)
        #expect(paused.capture == .paused)
        #expect(paused.leading == 56)
        #expect(paused.token == .none)
        #expect(paused.announcement == "Dictation paused")
        let resumed = live.handle(.resume)
        #expect(resumed.capture == .listening)

        // improve-notch-island O4: processing is the bar's Writing and the Strike its Ready.
        var processing = listening()
        let slow = processing.handle(.release(over150ms: true))
        #expect(slow.capture == .writing)
        #expect(slow.leading == 56)
        #expect(slow.announcement == "Writing")

        var fast = listening()
        let ready = fast.handle(.release(over150ms: false))
        #expect(ready.capture == .ready)
        #expect(ready.leading == 56)
        #expect(ready.showsLatencyFigure)

        var landed = listening()
        _ = landed.handle(.release(over150ms: true))
        let fromProcessing = landed.handle(.pasteDispatched(latencySeconds: 0.38, appName: "Slack"))
        #expect(fromProcessing.capture == .ready)
        #expect(fromProcessing.announcement == "Inserted into Slack, 0.38 seconds")
        let stood = landed.handle(.holdFinished)
        #expect(stood.capture == .rest)
        #expect(stood.leading == 0)
        #expect(stood.token == .land)

        var again = listening()
        _ = again.handle(.release(over150ms: true))
        let next = again.handle(
            .hotkey(modelCold: false, microphoneReady: true, appName: "Slack"))
        #expect(next.capture == .listening)
        #expect(next.token == .none)

        // improve-notch-island D16: a dictation that ends without Ready retracts; its notice is NoticeQueue's.
        var lost = listening()
        let ended = lost.handle(.ended)
        #expect(ended.capture == .rest)
        #expect(ended.leading == 0)
        #expect(ended.token == .retract)
        #expect(ended.notice == nil)

        var saved = listening()
        _ = saved.handle(.focusResolved(hasField: false))
        _ = saved.handle(.release(over150ms: true))
        let noField = saved.handle(.pasteDispatched(latencySeconds: 0.4, appName: nil))
        #expect(noField.capture == .rest)
        #expect(noField.token == .retract)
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
        }

        // add-dictation-history D4: the recovered count is announced with the catalog's words (L1).
        #expect(IslandAnnouncer.recovered(count: 2).text == "Recovered 2 dictations.")

        // A hotkey without a ready microphone starts nothing and hands NoticeQueue B1 (P0).
        var blocked = IslandMachine()
        let missing = blocked.handle(.hotkey(modelCold: false, microphoneReady: false, appName: nil))
        #expect(missing.capture == .rest)
        #expect(missing.leading == 0)
        #expect(missing.notice?.row == .b1)
        #expect(blocked.handle(.ended).capture == .rest)

        var cancel = listening()
        let retracted = cancel.handle(.cancel)
        #expect(retracted.capture == .rest)
        #expect(retracted.token == .retract)
        #expect(retracted.announcement == "Dictation cancelled")

        var stopped = listening()
        _ = stopped.handle(.pause)
        let fromPause = stopped.handle(.release(over150ms: true))
        #expect(fromPause.capture == .writing)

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

    @Test(arguments: [IslandDestination.pending, .field, .tray, .unknown], [4.0, 5.0])
    func silenceClearingRestoresTheListeningReading(destination: IslandDestination, elapsed: TimeInterval) {
        var machine = listening()
        switch destination {
        case .field: machine.handle(.focusResolved(hasField: true))
        case .tray: machine.handle(.focusResolved(hasField: false))
        case .unknown: machine.handle(.focusTimedOut)
        default: break
        }
        #expect(machine.handle(.tick(elapsed: 2.6)).destination == destination)
        #expect(machine.handle(.silence(microphone: "Test input")).destination == .noInput)
        #expect(machine.handle(.silence(microphone: "Test input")).destination == .noInput)
        #expect(machine.handle(.tick(elapsed: elapsed)).destination == .noInput)
        #expect(machine.handle(.silenceCleared).destination == (elapsed >= 5 ? .timer : destination))
    }

    @Test @MainActor func flushPrecedesCapture() {
        var order: [String] = []
        IslandMachine.commitHotkey(flush: { order.append("flush") }, capture: { order.append("capture") })
        #expect(order == ["flush", "capture"])
    }

    private func listening() -> IslandMachine {
        var machine = IslandMachine()
        _ = machine.handle(
            .hotkey(modelCold: false, microphoneReady: true, appName: "Slack"))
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
                "Inserted into Slack, 0.38 seconds", "Couldn't type into Figma, copied instead",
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
            .hotkey(modelCold: false, microphoneReady: true, appName: nil))
        #expect(!step.animatesPosition)
        #expect(!step.animatesSize)
        #expect(!step.animatesPath)
        #expect(step.token == .reduceMotionFade)
        // Writing under Reduce Motion is the bar's glyph still; the machine only names the state.
        let writing = machine.handle(.release(over150ms: true))
        #expect(writing.capture == .writing)
        #expect(!writing.animatesPath)
        var held = listening(reduceMotion: true)
        _ = held.handle(.pause)
        let stopped = held.handle(.release(over150ms: true))
        #expect(stopped.capture == .writing)
        let cancelled = listening(reduceMotion: true)
        var cancelling = cancelled
        #expect(cancelling.handle(.cancel).token == .reduceMotionFade)
    }

    private func listening(reduceMotion: Bool) -> IslandMachine {
        var machine = IslandMachine(reduceMotion: reduceMotion)
        _ = machine.handle(.hotkey(modelCold: false, microphoneReady: true, appName: nil))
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
    @Test func onlyTheSurfacePreferenceWaitsForTheStateBoundary() {
        let settings = IslandSettings.defaults
        #expect(settings.showHaloIn == .automatic)
        #expect(settings.showLatency)
        #expect(settings.showLastDictation)
        var gate = IslandSettingsApply(live: IslandSettings(showRecentDictations: true))
        gate.capturing = true
        let edit = IslandSettings(
            showHaloIn: .floatingBar, showLatency: false, showLastDictation: false,
            openOnClick: true, trackpadFeedback: false, showRecentDictations: false,
            keepNotices: .longer, attentionNotices: false, backgroundNotices: false)
        gate.edit(edit)
        var expected = edit
        expected.showHaloIn = .automatic
        #expect(gate.live == expected)
        #expect(gate.capturing)
        gate.stateBoundary()
        #expect(gate.live == edit)
    }

    /// improve-notch-island D20: the new Notch and Notices rows and their defaults.
    @Test func notchAndNoticeDefaults() {
        let settings = IslandSettings.defaults
        #expect(!settings.openOnClick)
        #expect(settings.trackpadFeedback)
        #expect(!settings.showRecentDictations)
        #expect(settings.keepNotices == .standard)
        #expect(settings.attentionNotices)
        #expect(settings.backgroundNotices)
        var conditions = NoticeQueue.Conditions()
        IslandSettings(keepNotices: .untilClosed, attentionNotices: false, backgroundNotices: false)
            .apply(to: &conditions)
        #expect(conditions.keepOnScreen == .untilClosed)
        #expect(!conditions.attentionNotices)
        #expect(!conditions.backgroundNotices)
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
        let peek = HoverMonitors.installed(phase: .aware)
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

@Suite struct DialSnapshotTests {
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
    @Test func iconButtonStrokeUsesBorderNotGold() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Sources/HaloUI/Island/NotchContentView.swift"),
            encoding: .utf8)
        #expect(source.contains("increaseContrast"))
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
            IslandGlyphs.glyph(capture: .ready, destination: .figure),
            IslandGlyphs.glyph(capture: .writing, destination: .timer),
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

@Suite struct RevealSnapshotTests {
    @Test func dragTypesStayEmpty() {
        #expect(IslandDragPolicy.registeredTypes.isEmpty)
        #expect(!IslandDragPolicy.dragWakesNotch)
    }
}
