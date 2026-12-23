import AppKit
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// What you see is what you hit (improve-notch-island D6): a shape that grows or shrinks under a still pointer flips
/// the panel's mouse handling with no event, a gaps refresh re-tests, and nothing is monitored at rest.
@MainActor @Suite struct NotchHitTestTests {
    @Test func hiddenNotchWindowsKeepTheirSpecifiedFloatingLevel() {
        let metrics = NotchMetrics.thisMac
        let windows: [NSPanel] = [
            NotchPanel(metrics: metrics, level: { -100 }, actions: NotchContentActions()),
            NotchSensorWindow(metrics: metrics),
        ]
        for window in windows {
            #expect(!window.isVisible)
            #expect(window.isFloatingPanel)
            #expect(window.level.rawValue == IslandPanelSpec.level)
            window.close()
        }
    }

    @Test func noMonitorsAtRest() async {
        let rig = NotchRig()
        await NotchRig.turn()
        #expect(rig.pointer.installs == 0)
        #expect(rig.host.hitTester?.monitorsInstalled == false)
        #expect(rig.canvas.ignoresMouseEvents)
        #expect(rig.canvas.commits.isEmpty)
    }

    @Test func noticeUnfoldsUnderStillPointer() async {
        let rig = NotchRig()
        // Below the housing, where only an expanded notice reaches.
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.t + 12)
        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        await NotchRig.turn()
        #expect(rig.host.committed == .notice(width: 320))
        #expect(rig.pointer.installed == 1)
        #expect(rig.canvas.ignoresMouseEvents == false)
    }

    @Test func animatedNoticeOnlyTakesClicksAfterCoveringTheStillPointer() throws {
        let rig = NotchRig(clock: { 10 })
        rig.update { $0.reduceMotion = false }
        let point = rig.global(x: 25, y: rig.metrics.t + 12)
        rig.pointer.location = point
        let panelSize = IslandPanelSpec.panelSize(metrics: rig.metrics)
        rig.canvas.presentedHullPath = NotchHullLayer.path(
            NotchLayout.target(.rest, metrics: rig.metrics), metrics: rig.metrics, panelSize: panelSize)

        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        let frame = try #require(rig.canvas.commits.last)
        try #require(frame.spring != nil)
        #expect(rig.host.hitTester?.contains(point) == false)
        #expect(rig.canvas.ignoresMouseEvents, "the target outline is not painted yet")

        rig.canvas.presentedHullPath = NotchHullLayer.path(frame.target, metrics: rig.metrics, panelSize: panelSize)
        let onFrame = try #require(rig.canvas.onHullFrame)
        onFrame()
        #expect(rig.host.hitTester?.contains(point) == true)
        #expect(!rig.canvas.ignoresMouseEvents, "coverage changes even without a mouse event")
        #expect(!rig.canvas.acceptsBodyClicks, "coverage does not open the controls' click gate")

        rig.canvas.presentedHullPath = NotchHullLayer.path(
            NotchLayout.target(.rest, metrics: rig.metrics), metrics: rig.metrics, panelSize: panelSize)
        onFrame()
        #expect(rig.canvas.ignoresMouseEvents, "a receding hull gives the covered point back without pointer motion")
    }

    @Test func mappedLongDestinationCommitsTheCompleteSentenceInTheNotch() throws {
        let rig = NotchRig(clock: { 10 })
        let app = "StudioX" + String(repeating: "W", count: 120) + "7"
        let notice = NoticeMapping.notice(for: .copiedInstead(.couldNotType, appName: app))
        rig.host.post(notice)

        let content = try #require(rig.canvas.commits.last?.content)
        guard case .notice(let rendered) = content.body, case .notice(let width) = content.shape else {
            Issue.record("The mapped notice did not reach the canvas")
            return
        }
        // The notice grows with a long name, up to its widest, and the sentence fits beside its icon and margins.
        let title = (rendered.title as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
        #expect(width > 320 && width <= HaloTokens.Island.expandedMaxWidth && title <= width - 92)
        #expect(rendered.title.hasPrefix("Couldn't type into Stu"))
        #expect(rendered.title.contains("\u{2026}"))
        #expect(rendered.title.hasSuffix("7."))
        #expect(content.accessibilityValue == "Couldn't type into \(app).")
        #expect(content.noticeSlots.compactMap { $0 }.first?.label == "Paste into \(app)")
    }

    @Test(arguments: [false, true])
    func noticeHoverTracksRightAlignedButtons(wide: Bool) throws {
        let rig = NotchRig(clock: { 10 })
        var notice = NoticeCatalog.d1(app: "Notes")
        if wide { notice.title = String(repeating: "Wide notice ", count: 12) }
        rig.host.post(notice)
        let width: CGFloat = wide ? 400 : 320
        try #require(rig.host.committed == .notice(width: width))
        try #require(rig.canvas.commits.last?.content.body == .notice(notice))
        try #require(rig.pointer.installed == 1)
        let y = rig.metrics.t + NotchContentState.rowTop + 14
        let rightEdge = width / 2 - 12

        rig.pointer.send(.moved, to: rig.global(x: rightEdge - 46, y: y))
        #expect(rig.canvas.commits.last?.content.hoveredControl == .noticeAction)
        rig.pointer.send(.moved, to: rig.global(x: rightEdge - 14, y: y))
        #expect(rig.canvas.commits.last?.content.hoveredControl == .close)

        if wide {
            let oldRightEdge = rightEdge - 80
            rig.pointer.send(.moved, to: rig.global(x: oldRightEdge - 46, y: y))
            #expect(rig.canvas.commits.last?.content.hoveredControl == nil)
            rig.pointer.send(.moved, to: rig.global(x: oldRightEdge - 14, y: y))
            #expect(rig.canvas.commits.last?.content.hoveredControl == nil)
        }
    }

    @Test func noticeRetractsAway() async throws {
        let rig = NotchRig()
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.t + 12)
        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        await NotchRig.turn()
        #expect(rig.canvas.ignoresMouseEvents == false)
        let close = try #require(rig.canvas.commits.last?.content.noticeSlots[7]?.action)
        rig.host.perform(close)
        await NotchRig.turn()
        #expect(rig.host.committed == nil)
        #expect(rig.canvas.ignoresMouseEvents)
        #expect(rig.pointer.installed == 0)
    }

    @Test func captureWingGrowsUnderPointerAndGapsRefreshCoversIt() async {
        let rig = NotchRig()
        rig.host.setGaps(left: 120, right: 120)
        // In the right wing, beside the housing.
        rig.pointer.location = rig.global(x: rig.metrics.n / 2 + 12, y: rig.metrics.h / 2)
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        await NotchRig.turn()
        #expect(rig.host.committed == .compactCapture(hovered: false))
        #expect(rig.canvas.ignoresMouseEvents == false)
        // The gaps shrink: the wing now lies in a covered band, which is click-through.
        rig.host.setGaps(left: 0, right: 0)
        await NotchRig.turn()
        #expect(rig.canvas.ignoresMouseEvents)
    }

    @Test func presentedCaptureHullExcludesCoveredBandsForClicksAndHover() {
        let canvas = FakeNotchCanvas()
        let pointer = NotchTestPointer()
        let metrics = NotchMetrics.thisMac
        let tester = NotchHitTester(target: canvas, pointer: pointer.provider, monitors: pointer.monitors)
        defer { tester.setShape(nil, bands: [], metrics: metrics) }
        let base = NotchLayout.target(.compactCapture(hovered: false), metrics: metrics)
        let grown = NotchLayout.target(.compactCapture(hovered: true), metrics: metrics)
        let bands = NotchLayout.coveredBands(
            .compactCapture(hovered: true), gapL: 0, gapR: 49, metrics: metrics)
        let panelSize = IslandPanelSpec.panelSize(metrics: metrics)
        let free = CGPoint(x: metrics.cx + 130, y: metrics.top - 16)
        let covered = CGPoint(x: metrics.cx - 120, y: metrics.top - 16)
        let fringe = CGPoint(x: metrics.cx, y: metrics.top - metrics.t - 2)

        canvas.presentedHullPath = NotchHullLayer.path(base, metrics: metrics, panelSize: panelSize)
        tester.setShape(grown, bands: bands, metrics: metrics, clickShape: base)
        #expect(!tester.retainsCaptureHover(at: fringe), "the target depth is not painted yet")

        canvas.presentedHullPath = NotchHullLayer.path(grown, metrics: metrics, panelSize: panelSize)
        #expect(tester.contains(free))
        #expect(tester.retainsCaptureHover(at: free))
        #expect(tester.region(at: covered) == .coveredBand)
        #expect(!tester.retainsCaptureHover(at: covered))
        #expect(!tester.contains(fringe))
        #expect(tester.retainsCaptureHover(at: fringe))

        pointer.location = covered
        tester.setBands([])
        #expect(!canvas.ignoresMouseEvents, "the covered sample is inside both paths")
        #expect(tester.retainsCaptureHover(at: covered))
        tester.setBands(bands)
        #expect(canvas.ignoresMouseEvents, "a gaps refresh returns the still pointer to click-through")
    }

    @Test func captureMembraneGrowsOnceAndKeepsNearbyClicksOutside() {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        rig.update { $0.reduceMotion = false }
        rig.host.setGaps(left: 120, right: 120)
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        let session = UUID()
        rig.update { $0.state = .listening(.toggle, sessionID: session) }

        let entry = rig.global(x: 0, y: rig.metrics.h / 2)
        let addedSilhouette = rig.global(x: 0, y: rig.metrics.t + 2)
        let outside = rig.global(x: 0, y: rig.metrics.t + 11)
        let start = rig.canvas.commits.count
        rig.pointer.send(.moved, to: addedSilhouette)
        #expect(rig.canvas.commits.count == start, "growth must start in the base silhouette")
        rig.pointer.send(.moved, to: entry)
        #expect(rig.host.committed == .compactCapture(hovered: true))
        #expect(rig.canvas.commits.count == start + 1)
        #expect(rig.canvas.ignoresMouseEvents == false)

        clock.now += 0.5
        rig.host.hoverTick(at: clock.now)
        rig.pointer.send(.moved, to: addedSilhouette)
        #expect(rig.host.committed == .compactCapture(hovered: true), "no second unfold on dwell")
        #expect(rig.canvas.commits.count == start + 1, "movement must not retarget the hull")
        #expect(rig.canvas.ignoresMouseEvents, "the added silhouette must not take nearby clicks")
        rig.pointer.send(.leftDown, to: addedSilhouette)
        #expect(rig.host.committed == .compactCapture(hovered: true))

        rig.pointer.send(.moved, to: outside)
        #expect(rig.host.committed == .compactCapture(hovered: false))
        rig.pointer.send(.moved, to: addedSilhouette)
        #expect(rig.canvas.commits.count == start + 2, "one contraction and no reentry from the fringe")
    }

    @Test func coldStartWaitsUntilFiveSecondsWhenFocusTimesOut() throws {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        rig.host.hotkey(modelCold: true, microphoneReady: true, appName: "Notes")
        #expect(rig.host.capture == .warming)
        #expect(try #require(rig.canvas.commits.last?.content).trailing == nil)

        clock.now = 10.1
        rig.host.focusReadDeadlineReached()
        #expect(rig.canvas.commits.last?.content.trailing == nil)
        clock.now = 14.999
        rig.host.captureElapsedTick()
        #expect(rig.canvas.commits.last?.content.trailing == nil)
        clock.now = 15
        rig.host.captureElapsedTick()
        #expect(rig.canvas.commits.last?.content.trailing == .text("00:05"))
    }

    @Test(arguments: [false, true])
    func coldStartShowsTheResolvedDestination(hasField: Bool) throws {
        let rig = NotchRig(clock: { 10 })
        rig.host.hotkey(modelCold: true, microphoneReady: true, appName: "Notes")
        #expect(try #require(rig.canvas.commits.last?.content).trailing == nil)

        rig.update {
            $0.expectsToKeepDictations = true
            $0.focus = HotkeyFocusSnapshot(hasTextField: hasField, appName: "Notes", isSecure: false)
        }
        let symbol = hasField ? "character.cursor.ibeam" : "tray.and.arrow.down"
        #expect(rig.canvas.commits.last?.content.trailing == .symbol(symbol))
    }

    @Test(arguments: [false, true])
    func coldStartBecomesListeningWithoutResolvingPendingFocus(focusTimesOut: Bool) throws {
        let rig = NotchRig(clock: { 10 })
        let id = UUID()
        rig.host.hotkey(modelCold: true, microphoneReady: true, appName: "Notes")
        #expect(rig.host.capture == .warming)
        rig.host.silence()
        #expect(rig.canvas.commits.last?.content.trailing == nil)

        rig.update { $0.state = .listening(.toggle, sessionID: id) }
        #expect(rig.host.capture == .listening)
        let listening = try #require(rig.canvas.commits.last?.content)
        if case .live(let mark)? = listening.leading {
            #expect(mark.kind == .listening(labeled: false))
        } else {
            Issue.record("Listening did not commit the live mark")
        }
        #expect(listening.trailing == nil)
        if focusTimesOut {
            rig.host.focusReadDeadlineReached()
            #expect(rig.canvas.commits.last?.content.trailing == nil)
        } else {
            rig.update { $0.focus = HotkeyFocusSnapshot(hasTextField: true, appName: "Notes", isSecure: false) }
            #expect(rig.canvas.commits.last?.content.trailing == .symbol("character.cursor.ibeam"))
        }

        rig.host.silence()
        #expect(rig.canvas.commits.last?.content.trailing == .symbol("mic.slash"))
        rig.host.silenceCleared()
        #expect(rig.canvas.commits.last?.content.trailing == (focusTimesOut ? nil : .symbol("character.cursor.ibeam")))
    }

    /// With more than one language the code takes the text cursor's place until the timer starts; a missing field or
    /// microphone keeps its own symbol (add-writing-styles-and-languages D7).
    @Test func theLanguageCodeTakesTheTextCursorsPlaceOnly() throws {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        let id = UUID()
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.update {
            $0.state = .listening(.toggle, sessionID: id)
            $0.language = ShownLanguage(code: "ES", name: "Spanish")
            $0.focus = HotkeyFocusSnapshot(hasTextField: true, appName: "Notes", isSecure: false)
        }
        #expect(rig.canvas.commits.last?.content.trailing == .text("ES"))
        #expect(rig.canvas.commits.last?.content.accessibilityValue.hasPrefix("Listening, Spanish") == true)
        rig.host.silence()
        #expect(rig.canvas.commits.last?.content.trailing == .symbol("mic.slash"))
        rig.host.silenceCleared()
        #expect(rig.canvas.commits.last?.content.trailing == .text("ES"))
        clock.now += 5
        rig.host.captureElapsedTick()
        #expect(rig.canvas.commits.last?.content.trailing == .text("00:05"))
    }

    @Test func aVoiceCommandShowsAndSaysNoLanguage() {
        let rig = NotchRig(clock: { 10 })
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.update {
            $0.state = .listening(.pushToTalk, sessionID: UUID())
            $0.isCommand = true
            $0.language = ShownLanguage(code: "ES", name: "Spanish")
            $0.focus = HotkeyFocusSnapshot(hasTextField: true, appName: "Notes", isSecure: false)
        }
        #expect(rig.canvas.commits.last?.content.trailing != .text("ES"))
        #expect(rig.canvas.commits.last?.content.accessibilityValue == "Listening for a command")
    }

    @Test func aMissingFieldKeepsItsSymbolWithSeveralLanguages() {
        let rig = NotchRig(clock: { 10 })
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.update {
            $0.expectsToKeepDictations = true
            $0.language = ShownLanguage(code: "ES", name: "Spanish")
            $0.focus = HotkeyFocusSnapshot(hasTextField: false, appName: "Notes", isSecure: false)
        }
        #expect(rig.canvas.commits.last?.content.trailing == .symbol("tray.and.arrow.down"))
    }

    @Test func pausedCaptureDiscardsItsPreviousSilenceReading() {
        let rig = NotchRig(clock: { 10 })
        let id = UUID()
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.update {
            $0.state = .listening(.toggle, sessionID: id)
            $0.focus = HotkeyFocusSnapshot(hasTextField: true, appName: "Notes", isSecure: false)
            $0.microphone = "Fixture input"
        }
        rig.host.silence()
        #expect(rig.canvas.commits.last?.content.trailing == .symbol("mic.slash"))
        #expect(rig.canvas.commits.last?.content.accessibilityValue == "No microphone input from Fixture input")

        rig.update { $0.state = .paused(.toggle, sessionID: id) }
        #expect(rig.canvas.commits.last?.content.trailing == .text("00:00"))
        rig.host.silence()
        rig.update { $0.state = .listening(.toggle, sessionID: id) }
        #expect(rig.canvas.commits.last?.content.trailing == .symbol("character.cursor.ibeam"))
    }

    @Test(arguments: [false, true])
    func earlyPauseOrWritingShowsFrozenElapsedTime(writes: Bool) throws {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        let id = UUID()
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.update {
            $0.state = .listening(.toggle, sessionID: id)
            $0.focus = HotkeyFocusSnapshot(hasTextField: true, appName: "Notes", isSecure: false)
        }
        #expect(rig.canvas.commits.last?.content.trailing == .symbol("character.cursor.ibeam"))
        #expect(rig.canvas.commits.last?.content.trailingLifted == false)
        rig.pointer.send(.moved, to: rig.global(x: 0, y: rig.metrics.h / 2))
        #expect(rig.canvas.commits.last?.content.trailingLifted == true)

        clock.now = 12.75
        rig.update {
            $0.state = writes ? .finalizing(sessionID: id) : .paused(.toggle, sessionID: id)
        }
        let hovered = try #require(rig.canvas.commits.last?.content)
        #expect(hovered.trailing == .text("00:02"))
        #expect(hovered.accessibilityValue == (writes ? "Writing" : "Dictation paused"))
        #expect(hovered.trailingLifted == writes)
        #expect(rig.host.committed == .compactCapture(hovered: true))

        clock.now = 20
        rig.update { $0.increaseContrast.toggle() }
        #expect(rig.canvas.commits.last?.content.trailing == .text("00:02"))
        rig.pointer.send(.moved, to: rig.global(x: 400, y: 400))
        #expect(rig.host.committed == .compactCapture(hovered: false))
        #expect(rig.canvas.commits.last?.content.trailing == .text("00:02"))
        #expect(rig.canvas.commits.last?.content.trailingLifted == false)
        if !writes {
            rig.update { $0.state = .finalizing(sessionID: id) }
            #expect(rig.canvas.commits.last?.content.trailing == .text("00:02"))
        }
    }

    @Test(arguments: [3.75, 6.75])
    func resumeKeepsElapsedTimeAcrossCaptureSegments(activeBeforePause: TimeInterval) {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        let id = UUID()
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.update {
            $0.state = .listening(.toggle, sessionID: id)
            $0.focus = HotkeyFocusSnapshot(hasTextField: true, appName: "Notes", isSecure: false)
        }

        clock.now += activeBeforePause
        rig.host.captureElapsedTick()
        rig.update { $0.state = .paused(.toggle, sessionID: id) }
        let paused = rig.canvas.commits.last?.content
        #expect(paused?.trailing == .text(activeBeforePause < 5 ? "00:03" : "00:06"))
        clock.now = 50
        rig.host.captureElapsedTick()
        #expect(rig.canvas.commits.last?.content == paused)

        rig.update { $0.state = .listening(.toggle, sessionID: id) }
        clock.now = 51.25
        rig.host.captureElapsedTick()
        #expect(rig.canvas.commits.last?.content.trailing == .text(activeBeforePause < 5 ? "00:05" : "00:08"))

        clock.now = 52.5
        rig.update { $0.state = .finalizing(sessionID: id) }
        let writing = rig.canvas.commits.last?.content
        #expect(writing?.trailing == .text(activeBeforePause < 5 ? "00:06" : "00:09"))
        clock.now = 80
        rig.host.captureElapsedTick()
        #expect(rig.canvas.commits.last?.content == writing)

        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.update { $0.state = .listening(.toggle, sessionID: UUID()) }
        clock.now = 85
        rig.host.captureElapsedTick()
        #expect(rig.canvas.commits.last?.content.trailing == .text("00:05"))
    }

    @Test func dialGateOpeningRetestsStillPointer() async throws {
        let rig = NotchRig()
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.pointer(.leftDown, NotchPointer(location: rig.pointer.location, buttons: 1))
        // The pointer now rests in the dial's body; the gate opens 242 ms after the unfold.
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.t + 30)
        await NotchRig.turn()
        #expect(rig.host.committed?.isExpanded == true)
        #expect(rig.canvas.acceptsBodyClicks == false)
        try await Task.sleep(for: .milliseconds(320))
        #expect(rig.canvas.acceptsBodyClicks)
        #expect(rig.canvas.ignoresMouseEvents == false)
    }

    @Test func aMountedDialGuardsInsertAfterTheSlotsSwapUnderAStillPointer() async throws {
        final class Probe {
            var now: TimeInterval = 10
            var actions: NotchContentActions?
            var calls: [DialAction] = []
        }
        let probe = Probe()
        let pointer = NotchTestPointer()
        let metrics = NotchMetrics.thisMac
        var noticeDeps = NoticeCenter.Dependencies()
        noticeDeps.defaults = NotchRig.scratchDefaults()
        var deps = IslandHost.Dependencies(
            makeCanvas: { metrics, actions in
                probe.actions = actions
                return LiveNotchCanvas(metrics: metrics, level: { -100 }, actions: actions, sensor: { _ in })
            },
            notices: NoticeCenter(noticeDeps))
        deps.clock = { probe.now }
        deps.pointer = pointer.provider
        deps.monitors = pointer.monitors
        deps.popUpMenuOnScreen = { false }
        deps.perform = {
            probe.calls.append($0)
            return true
        }
        let host = IslandHost(deps)
        defer { host.setScreenSuppressed(true) }
        var snapshot = IslandHost.Snapshot()
        snapshot.surface = .island
        snapshot.metrics = metrics
        snapshot.reduceMotion = true
        host.update(snapshot)
        pointer.location = CGPoint(x: metrics.cx, y: metrics.top - metrics.h / 2)
        host.pointer(.leftDown, NotchPointer(location: pointer.location, buttons: 1))
        let canvas = try #require(host.canvas as? LiveNotchCanvas)
        let actions = try #require(probe.actions)
        let rest = try #require(host.committed)
        #expect(rest == .dial(withText: false))
        let dial = NotchContentState(metrics: metrics, shape: rest)
        let primary = dial.controlSlotFrame(0)
        let primaryPoint = CGPoint(
            x: metrics.cx - dial.panelSize.width / 2 + dial.column.x + primary.x + primary.width / 2,
            y: metrics.top - metrics.t - NotchContentState.rowTop - 14)
        pointer.location = primaryPoint
        probe.now = 10.5
        try await waitUntil(timeout: waitLimit(.seconds(2))) { canvas.acceptsBodyClicks }

        // Start through the menu path, which can replace the open dial's Start slot in place.
        probe.now = 11
        snapshot.state = .listening(.toggle, sessionID: UUID())
        host.update(snapshot)
        #expect(host.committed == .capturingDial)
        #expect(canvas.panel.isVisible)
        let insert = try #require(DialCatalog.slots(for: host.dialInputs(now: 11))[0])
        #expect(insert.action == .insertNow)

        func clickInsert() {
            pointer.send(.leftDown, to: primaryPoint)
            // AppKit's hosting view admits the pointer before SwiftUI dispatches this button callback.
            if canvas.panel.content.host.acceptsClicks { actions.perform(insert.action) }
        }
        probe.now = 11.29
        snapshot.increaseContrast = true
        host.update(snapshot)
        clickInsert()
        #expect(probe.calls.isEmpty, "the replacement slot must ignore the early click")

        probe.now = 11.31
        try await waitUntil(timeout: waitLimit(.seconds(2))) { canvas.acceptsBodyClicks }
        clickInsert()
        #expect(probe.calls == [.insertNow])

        probe.now = 17
        host.captureElapsedTick()
        #expect(host.capture == .listening)
        #expect(canvas.acceptsBodyClicks, "a normal timer update must not re-arm the swap gate")
    }

    @Test func retainedNoticeCloseCannotDismissItsReplacement() throws {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        let outgoing = try #require(rig.canvas.commits.last?.content)
        let send = try #require(rig.canvas.actions?.perform)
        let oldClose = try #require(outgoing.noticeSlots[7]?.action)
        let retainedClose = { send(oldClose) }

        clock.now += 1
        rig.host.post(NoticeCatalog.d2())
        let successor = try #require(rig.canvas.commits.last?.content)
        let successorID = try #require(successor.noticePresentationID)
        #expect(successorID != outgoing.noticePresentationID)
        let currentClose = try #require(successor.noticeSlots[7]?.action)

        clock.now += 1
        retainedClose()
        #expect(rig.notices.queue.visible?.presentationID == successorID)
        send(currentClose)
        #expect(rig.notices.queue.visible == nil)
    }

    @Test func replacementNoticeActionWaitsForTheSwapGateWithoutRearmingOnRepaint() throws {
        let clock = MenuProbe()
        var effects = NoticeCenter.Effects()
        var opened = 0
        effects.chooseMicrophone = { opened += 1 }
        let rig = NotchRig(effects: effects, clock: { clock.now })
        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        clock.now += 1
        rig.update { $0.increaseContrast = true }
        try #require(rig.canvas.acceptsBodyClicks)

        let swapAt = clock.now
        rig.host.post(NoticeCatalog.d12())
        let successor = try #require(rig.canvas.commits.last?.content)
        let action = try #require(successor.noticeSlots[6]?.action)
        let send = try #require(rig.canvas.actions?.perform)
        #expect(!rig.canvas.acceptsBodyClicks)

        clock.now = swapAt + 0.299
        rig.update { $0.increaseContrast = false }
        #expect(!rig.canvas.acceptsBodyClicks, "the new action must not take a click at 299 ms")
        // Like the panel's hosting view, only dispatch the button if body clicks are allowed.
        if rig.canvas.acceptsBodyClicks { send(action) }
        #expect(opened == 0)
        try #require(rig.notices.queue.visible?.presentationID == successor.noticePresentationID)

        clock.now = swapAt + 0.300
        rig.update { $0.increaseContrast = true }
        #expect(rig.canvas.acceptsBodyClicks, "the same card's repaint must not restart the wait")
        if rig.canvas.acceptsBodyClicks { send(action) }
        #expect(opened == 1)
        #expect(rig.notices.queue.visible == nil)
    }

    @Test func clickOutsideClosesExpandedView() async {
        let rig = NotchRig()
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.pointer(.leftDown, NotchPointer(location: rig.pointer.location, buttons: 1))
        #expect(rig.host.committed?.isExpanded == true)
        let outside = rig.global(x: 400, y: 400)
        rig.pointer.location = outside
        rig.host.pointer(.leftDown, NotchPointer(location: outside, buttons: 1))
        await NotchRig.turn()
        #expect(rig.host.committed?.isExpanded != true)
        #expect(rig.canvas.ignoresMouseEvents)
    }

    @Test func compactNoticeAcknowledgesEntryBeforeDwellAndReversesAfterExitGrace() throws {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        let housing = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.pointer.location = housing
        rig.host.post(NoticeCatalog.l1(count: 1))
        try #require(rig.notices.queue.visible?.form == .compact)
        let base = try #require(rig.canvas.commits.last)
        #expect(base.content.shape == .compactNotice(hovered: false))
        #expect(base.content.trailing == .symbol("tray.and.arrow.down"))

        // A notice posted under a parked pointer does not react until a new motion arrives.
        clock.now += 0.2
        rig.host.hoverTick(at: clock.now)
        #expect(rig.canvas.commits.last?.content.shape == .compactNotice(hovered: false))
        rig.pointer.send(.moved, to: housing)
        let entered = try #require(rig.canvas.commits.last)
        #expect(entered.content.shape == .compactNotice(hovered: true))
        #expect(entered.content.trailing == .symbol("chevron.down"))
        #expect(entered.target.w == base.target.w + 6)
        #expect(entered.target.d == rig.metrics.t)
        #expect(rig.notices.queue.visible?.form == .compact)
        #expect(rig.notices.queue.visible?.deadline == nil)

        clock.now += 0.02
        let exited = clock.now
        // Below the hull but still in its keep zone, so an expanded dial would not close here.
        let below = rig.global(x: 0, y: rig.metrics.t + 5)
        try #require(rig.host.hitTester?.region(at: below) == .keepZone)
        rig.pointer.send(.moved, to: below)
        #expect(rig.canvas.commits.last?.content.shape == .compactNotice(hovered: true))
        #expect(rig.notices.queue.visible?.deadline != nil)

        clock.now = exited + 0.099
        rig.host.hoverTick(at: clock.now)
        #expect(rig.canvas.commits.last?.content.trailing == .symbol("chevron.down"))
        clock.now = exited + 0.101
        rig.host.hoverTick(at: clock.now)
        #expect(rig.canvas.commits.last?.content.shape == .compactNotice(hovered: false))
        #expect(rig.canvas.commits.last?.content.trailing == .symbol("tray.and.arrow.down"))
        #expect(rig.canvas.commits.last?.target == base.target)
        #expect(rig.notices.queue.visible?.form == .compact)
    }

    @Test func compactNoticeStaysPausedThroughDwellExpansion() throws {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.post(NoticeCatalog.h2())
        #expect(rig.notices.queue.visible?.form == .compact)
        let deadline = try #require(rig.notices.queue.visible?.deadline)
        // A notice arriving under a still pointer does not pause.
        #expect(deadline == clock.now + 6)

        clock.now = deadline - 0.4
        rig.host.pointer(.moved, rig.pointer.provider())
        #expect(rig.notices.queue.visible?.deadline == nil)
        clock.now += 0.06
        rig.host.hoverTick(at: clock.now)
        clock.now += 0.26
        rig.host.hoverTick(at: clock.now)
        #expect(rig.notices.queue.visible?.form == .expanded)
        #expect(rig.notices.queue.visible?.deadline == nil)

        clock.now = deadline + 1
        rig.host.pointer(.moved, rig.pointer.provider())
        #expect(rig.notices.queue.visible?.deadline == nil)
        rig.pointer.location = rig.global(x: 400, y: 400)
        rig.host.pointer(.moved, rig.pointer.provider())
        #expect(rig.notices.queue.visible?.deadline == clock.now + 1)
    }

    @Test func compactConfirmationResumesWhenGapsCoverThePointer() throws {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        rig.host.setGaps(left: 120, right: 120)
        rig.pointer.location = rig.global(x: rig.metrics.n / 2 + 12, y: rig.metrics.h / 2)
        rig.host.post(NoticeCatalog.c2())
        let deadline = try #require(rig.notices.queue.visible?.deadline)

        clock.now = deadline - 0.4
        rig.host.pointer(.moved, rig.pointer.provider())
        #expect(rig.notices.queue.visible?.deadline == nil)
        clock.now += 0.32
        rig.host.hoverTick(at: clock.now)
        #expect(rig.notices.queue.visible?.form == .compact)
        #expect(rig.notices.queue.visible?.deadline == nil)

        rig.host.setGaps(left: 0, right: 0)
        #expect(rig.notices.queue.visible?.deadline == clock.now + 1)
    }

    private final class MenuProbe {
        var open = false
        var now = 10.0
        var track: () -> Void = {}
        var reads = 0
    }

    @Test(arguments: ["hover", "click", "shortcut"])
    func previewExpiresOnlyForAStationaryHover(openedBy: String) async throws {
        let probe = MenuProbe()
        let pointer = NotchTestPointer()
        let metrics = NotchMetrics.thisMac
        let ended = Date(timeIntervalSinceReferenceDate: 1_000)
        var date = ended.addingTimeInterval(119)
        var noticeDeps = NoticeCenter.Dependencies()
        noticeDeps.defaults = NotchRig.scratchDefaults()
        var deps = IslandHost.Dependencies(
            makeCanvas: { metrics, actions in
                LiveNotchCanvas(metrics: metrics, level: { -100 }, actions: actions, sensor: { _ in })
            }, notices: NoticeCenter(noticeDeps))
        deps.clock = { probe.now }
        deps.date = { date }
        deps.pointer = pointer.provider
        deps.monitors = pointer.monitors
        deps.popUpMenuOnScreen = { false }
        let host = IslandHost(deps)
        defer { host.setScreenSuppressed(true) }
        let words = "Synthetic words for the notch preview."
        var snapshot = IslandHost.Snapshot()
        snapshot.surface = .island
        snapshot.metrics = metrics
        snapshot.reduceMotion = true
        snapshot.settings.showLastDictation = true
        snapshot.lastTranscript = LastTranscript(
            text: words, language: .en, time: ended, cancelled: false, sessionID: UUID())
        snapshot.lastOutcome = .failed(.copiedInstead(.couldNotType, appName: "Notes"))
        snapshot.lastOutcomeDate = ended
        snapshot.hallmark = .init(text: "on this Mac", help: "Synthetic hallmark help")
        host.update(snapshot)
        pointer.location = CGPoint(x: metrics.cx, y: metrics.top - metrics.h / 2)
        if openedBy == "hover" {
            host.reachedSensor()
            probe.now = 10.06
            host.hoverTick(at: probe.now)
            probe.now = 10.31
            host.hoverTick(at: probe.now)
        } else if openedBy == "click" {
            host.pointer(.leftDown, NotchPointer(location: pointer.location, buttons: 1))
        } else {
            host.showControls()
        }

        let canvas = try #require(host.canvas as? LiveNotchCanvas)
        try #require(canvas.panel.isVisible)
        try #require(host.committed == .dial(withText: true))
        guard case .dial(let full)? = host.committedContent?.body else {
            Issue.record("The mounted dial did not receive a body")
            return
        }
        #expect(full.text == words)
        #expect(full.hallmark?.help == "Synthetic hallmark help")
        #expect(canvas.panel.content.host.stateValue.contains("Copied, not typed"))

        date = ended.addingTimeInterval(120)
        if openedBy == "hover" {
            // Let the scheduled wake redraw the real panel. Do not send any pointer, state or hover tick.
            try await waitUntil(timeout: waitLimit(.seconds(3))) { host.committed == .dial(withText: false) }
        } else {
            host.update(snapshot)
        }
        let shape = NotchShapeState.dial(withText: openedBy != "hover")
        #expect(host.committed == shape)
        #expect(canvas.panel.content.hull.target == NotchLayout.target(shape, metrics: metrics))
        guard case .dial(let remaining)? = host.committedContent?.body else {
            Issue.record("The dial closed instead of updating its preview")
            return
        }
        // The view only mounts the text, its help tag and its AX label when this value exists.
        #expect(remaining.text == (openedBy == "hover" ? nil : words))
        #expect(remaining.hallmark == (openedBy == "hover" ? nil : snapshot.hallmark))
        #expect(remaining.slots == full.slots)
        #expect(canvas.panel.content.host.stateValue.hasPrefix("Notes"))
    }

    @Test func hoverChecksMenusAtIntentBoundariesRatherThanOnEveryMoveOrTick() {
        let menu = MenuProbe()
        let rig = NotchRig(
            clock: { menu.now },
            popUpMenuOnScreen: {
                menu.reads += 1
                return menu.open
            })
        let target = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.pointer.location = target
        rig.host.reachedSensor()
        for i in 1...4 {
            menu.now = 10 + Double(i) * 0.01
            rig.host.pointer(.moved, rig.pointer.provider())
            rig.host.hoverTick(at: menu.now)
        }
        #expect(menu.reads == 1)
        menu.now = 10.06
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed == .aware(notice: false))
        #expect(menu.reads == 2)
        menu.open = true
        menu.now = 10.31
        rig.host.hoverTick(at: menu.now)
        #expect(menu.reads == 3)
        #expect(rig.host.committed == nil, "a popup at commit time must retract Aware, not open the dial")
    }

    @Test func settledHubDoesNotScheduleHoverWork() async throws {
        let menu = MenuProbe()
        let rig = NotchRig(
            clock: { menu.now },
            popUpMenuOnScreen: {
                menu.reads += 1
                return menu.open
            })
        rig.update {
            $0.settings.showRecentDictations = true
            $0.historyOn = true
        }
        rig.host.setShelf([
            NotchShelfRow(
                id: "earlier", time: "13:41", app: "Notes", duration: 4, preview: "Fixture", outcome: .inserted)
        ])
        let target = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.pointer.location = target
        rig.host.pointer(.leftDown, rig.pointer.provider())
        rig.host.perform(.toggleRecent)
        guard case .hub? = rig.host.committed else {
            Issue.record("Recent did not open the hub")
            return
        }
        try await waitUntil(timeout: waitLimit(.seconds(2))) { rig.host.restCost.scheduledTimers == 0 }
        let reads = menu.reads
        rig.pointer.send(.moved, to: target)
        #expect(menu.reads == reads)
        #expect(rig.host.restCost.scheduledTimers == 0)
        rig.pointer.send(.leftDown, to: rig.global(x: 400, y: 400))
        #expect(rig.host.committed?.isExpanded != true)
    }

    @Test func topEdgeExitNeedsTwoSpacedOutsideSamples() {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.pointer(.leftDown, rig.pointer.provider())
        rig.pointer.send(.moved, to: rig.global(x: 400, y: 1))
        clock.now = 10.081
        rig.host.hoverTick(at: clock.now)
        clock.now = 10.111
        rig.host.hoverTick(at: clock.now)
        #expect(rig.host.committed?.isExpanded == true)
        clock.now = 10.162
        rig.host.hoverTick(at: clock.now)
        #expect(rig.host.committed?.isExpanded != true)
    }

    @Test func oneMotionSchedulesTheDwellAndOneExitSchedulesTheClose() async throws {
        let rig = NotchRig()
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.reachedSensor()
        try await waitUntil(timeout: waitLimit(.seconds(2))) { rig.host.committed?.isExpanded == true }

        rig.pointer.send(.moved, to: rig.global(x: 400, y: 400))
        #expect(rig.host.committed?.isExpanded == true)
        try await waitUntil(timeout: waitLimit(.seconds(2))) { rig.host.committed == nil }
    }

    @Test func menuGuardLeavesNoHoverWorkAtRestAndRecoversOnSensorReentry() {
        let menu = MenuProbe()
        let rig = NotchRig(
            clock: { menu.now },
            popUpMenuOnScreen: {
                menu.reads += 1
                return menu.open
            })
        let target = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.pointer.location = target
        menu.open = true
        rig.host.reachedSensor()
        #expect(rig.canvas.sensorActive)
        #expect(rig.host.restCost.eventMonitors == 0)
        #expect(rig.host.restCost.scheduledTimers == 0)
        #expect(menu.reads == 1)

        menu.open = false
        menu.now += 1
        rig.host.pointer(.moved, rig.pointer.provider())
        #expect(rig.host.committed == nil)
        #expect(rig.host.restCost.scheduledTimers == 0)
        #expect(menu.reads == 1)

        let justOutside = rig.global(x: 0, y: rig.metrics.h + 1)
        rig.pointer.location = justOutside
        rig.host.pointer(.moved, rig.pointer.provider())
        rig.pointer.location = target
        menu.open = true
        rig.host.reachedSensor()
        #expect(menu.reads == 2, "re-entry must check for a still-open pop-up")
        #expect(rig.host.restCost.scheduledTimers == 0)

        rig.pointer.location = justOutside
        rig.host.pointer(.moved, rig.pointer.provider())
        rig.pointer.location = target
        menu.open = false
        menu.now += 1
        rig.host.reachedSensor()
        #expect(menu.reads == 3)
        menu.now += 0.4
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed?.isExpanded == true)
    }

    @Test func aMenuAppearingDuringStationaryDwellRetractsAware() {
        let menu = MenuProbe()
        let rig = NotchRig(clock: { menu.now }, popUpMenuOnScreen: { menu.open })
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.reachedSensor()
        menu.now = 10.06
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed == .aware(notice: false))
        #expect(!rig.canvas.sensorActive)

        menu.open = true
        menu.now = 10.31
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed == nil)

        menu.open = false
        rig.host.pointer(.moved, rig.pointer.provider())
        menu.now = 10.7
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed == nil)

        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h + 1)
        rig.host.pointer(.moved, rig.pointer.provider())
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.reachedSensor()
        menu.now = 11.1
        rig.host.hoverTick(at: menu.now)
        #expect(rig.host.committed?.isExpanded == true)
    }

    @Test func staleNormalWindowCannotEnableDwellInTheNewEnvironment() {
        var screen = IslandFullScreenState()
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        rig.update { screen.apply(to: &$0) }
        #expect(rig.host.snapshot.clickOnly)

        let normal = screen.generation
        let acceptedNormal = screen.accept(.normalWindow, generation: normal)
        #expect(acceptedNormal)
        rig.update { screen.apply(to: &$0) }
        #expect(!rig.host.snapshot.clickOnly)
        rig.update {
            $0.metrics?.visibleFrame = rig.metrics.frame
            screen.apply(to: &$0)
        }
        #expect(rig.host.snapshot.clickOnly, "a normal window cannot override an auto-hiding menu bar")
        rig.update {
            $0.metrics = rig.metrics
            screen.apply(to: &$0)
        }

        let stale = screen.generation
        screen.invalidate()
        rig.update { screen.apply(to: &$0) }
        let current = screen.generation
        let acceptedStale = screen.accept(.normalWindow, generation: stale)
        #expect(!acceptedStale)
        rig.update { screen.apply(to: &$0) }
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.reachedSensor()
        clock.now += 0.06
        rig.host.hoverTick(at: clock.now)
        clock.now += 0.4
        rig.host.hoverTick(at: clock.now)
        #expect(rig.host.committed == .aware(notice: false))

        let acceptedFullScreen = screen.accept(.attributeTrue, generation: current)
        #expect(acceptedFullScreen)
        rig.update { screen.apply(to: &$0) }
        #expect(rig.host.snapshot.fullScreen)
        #expect(rig.host.snapshot.clickOnly)
        rig.host.showControls()
        #expect(rig.host.committed?.isExpanded == true)
    }

    @Test func clickOnlyEnvironmentKeepsAwareVisibleWithoutOpeningOnDwell() {
        let clock = MenuProbe()
        let rig = NotchRig(clock: { clock.now })
        rig.update {
            $0.clickOnly = true
            $0.reduceMotion = false
        }
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.reachedSensor()
        clock.now += 0.06
        rig.host.hoverTick(at: clock.now)
        #expect(rig.host.committed == .aware(notice: false))
        #expect(rig.canvas.commits.last?.content.lowerEdge == true)
        clock.now += 0.5
        rig.host.hoverTick(at: clock.now)
        #expect(rig.host.committed == .aware(notice: false))
        rig.host.pointer(.leftDown, rig.pointer.provider())
        #expect(rig.host.committed?.isExpanded == true)
    }

    @Test func compactHoverOnTheHousingLineShowsAnEdgeWithMotionOn() {
        let rig = NotchRig(clock: { 10 })
        rig.update {
            $0.metrics?.visibleFrame = rig.metrics.frame
            $0.reduceMotion = false
        }
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        #expect(rig.canvas.commits.last?.content.lowerEdge == false)
        rig.pointer.send(.moved, to: rig.global(x: 0, y: rig.metrics.h / 2))
        #expect(rig.host.committed == .compactCapture(hovered: true))
        #expect(rig.canvas.commits.last?.content.lowerEdge == true)
    }

    @Test func anExternalMenuBlocksNewClickAndShortcutReveals() {
        let rig = NotchRig(popUpMenuOnScreen: { true })
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.pointer(.leftDown, NotchPointer(location: rig.pointer.location, buttons: 1))
        #expect(rig.host.committed == nil)
        rig.host.showControls()
        #expect(rig.host.committed == nil)
    }

    @Test func notchToolMenusKeepTheirDialAnchorWhileTracking() {
        let menu = MenuProbe()
        let rig = NotchRig(
            clock: { menu.now }, popUpMenuOnScreen: { menu.open },
            perform: { _ in
                menu.track()
                return true
            })
        rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
        rig.host.showControls()
        menu.track = {
            menu.open = true
            rig.host.pointer(.moved, rig.pointer.provider())
            rig.host.hoverTick(at: menu.now)
            #expect(rig.host.committed?.isExpanded == true)
            menu.open = false
        }
        rig.host.perform(.showMore)
        rig.host.perform(.chooseMicrophone)
        menu.track = {}
        #expect(rig.host.committed?.isExpanded == true)
    }
}
