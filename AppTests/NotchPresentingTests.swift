import AppKit
import Carbon.HIToolbox
import HaloCore
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// Hide While Presenting and Halo's hidden status item (improve-notch-island D7, D8).
@MainActor @Suite(.serialized) struct NotchPresentingTests {
    private static let session = UUID()

    @Test(arguments: [false, true]) func visibleBarOrdersOutSynchronouslyForPresentingOrLock(lock: Bool) throws {
        let fixture = BarFixture()
        defer { fixture.stop() }
        fixture.host.post(NoticeCatalog.b2(device: "Synthetic input"))
        #expect(fixture.notices.queue.visible?.notice.row == .b2)
        let panel = try fixture.visiblePanel()

        if lock {
            fixture.host.setScreenSuppressed(true)
        } else {
            fixture.setPresenting(true)
            #expect(fixture.visibilityAtPresentingAnnouncement == false)
        }
        #expect(!panel.isVisible && panel.ignoresMouseEvents)
        #expect(fixture.notices.queue.visible == nil)

        if lock {
            fixture.host.setScreenSuppressed(false)
        } else {
            fixture.setPresenting(false)
        }
        fixture.notices.close()
        fixture.beginCapture()
        #expect(try fixture.visiblePanel() === panel)
        if lock {
            fixture.host.setScreenSuppressed(true)
        } else {
            fixture.setPresenting(true)
            #expect(fixture.visibilityAtPresentingAnnouncement == false)
        }
        #expect(!panel.isVisible && panel.ignoresMouseEvents)
    }

    @Test(arguments: [false, true])
    func userHiddenBarShowsTheConfirmationThenOnlyBlockers(untilRelaunch: Bool) async throws {
        let clock = TestClock()
        let fixture = BarFixture(noticeClock: clock)
        defer { fixture.stop() }
        fixture.host.setStatusItemHidden(true)
        var snapshot = fixture.host.snapshot
        snapshot.hide = untilRelaunch ? .hiddenUntilNextLaunch : .hiddenForOneHour
        fixture.host.update(snapshot)

        let confirmation = try #require(fixture.notices.queue.visible)
        #expect(confirmation.notice.row == .c1 && confirmation.surface == .floatingBar)
        let confirmationPanel = try fixture.visiblePanel()
        let confirmationSize = FloatingBarFrame.size(for: .notice(confirmation.notice))
        #expect(confirmationPanel.frame.size == confirmationSize)
        let deadline = try #require(confirmation.deadline)
        try #require(await eventually { clock.sleepers == 1 })
        clock.advance(by: .seconds(deadline))
        try #require(await eventually { fixture.notices.queue.visible == nil })
        #expect(fixture.notices.queue.conditions.hidden)
        try #require(await eventually { !fixture.hasVisibleBar })

        fixture.host.post(NoticeCatalog.h1())
        fixture.host.post(NoticeCatalog.d1(app: "Synthetic editor"))
        #expect(fixture.notices.queue.visible == nil)
        #expect(!fixture.hasVisibleBar)

        let blocker = NoticeCatalog.b2(device: "Synthetic input")
        fixture.host.post(blocker)
        #expect(fixture.notices.queue.visible?.notice == blocker)
        let panel = try fixture.visiblePanel()
        let size = FloatingBarFrame.size(for: .notice(blocker))
        #expect(panel.frame.size == size && !panel.ignoresMouseEvents)

        if untilRelaunch {
            fixture.setPresenting(true)
            #expect(fixture.visibilityAtPresentingAnnouncement == false)
        } else {
            fixture.host.setScreenSuppressed(true)
        }
        #expect(!panel.isVisible && panel.ignoresMouseEvents)
        #expect(fixture.notices.queue.visible == nil)
        fixture.host.post(blocker)
        #expect(!panel.isVisible && fixture.notices.queue.visible == nil)
    }

    @Test func floatingCardHoverSurvivesAnInPlaceUpdateAndResumesOnExit() async throws {
        let clock = TestClock()
        let fixture = BarFixture(noticeClock: clock)
        defer { fixture.stop() }
        let notice = NoticeCatalog.b1()
        fixture.host.post(notice)
        let panel = try fixture.visiblePanel()
        // The panel's content is the material container (issue #118); the hosting view inside it tracks the card.
        let content = try #require(panel.contentView)
        let hosting = try #require(
            ([content] + content.subviews).first { view in
                view.trackingAreas.contains { $0.userInfo?["floatingNotice"] != nil }
            })
        let area = try #require(hosting.trackingAreas.first { $0.userInfo?["floatingNotice"] != nil })
        let owner = try #require(area.owner as? NSResponder)
        #expect(area.rect == hosting.bounds)
        try #require(await eventually { clock.sleepers == 1 })
        clock.advance(by: .seconds(7.5))
        owner.mouseEntered(with: try hoverEvent(.mouseEntered, panel: panel))
        #expect(fixture.notices.queue.visible?.pausedRemaining == 0.5)
        #expect(fixture.notices.scheduledTimerCount == 0)
        clock.advance(by: .seconds(1))
        #expect(fixture.notices.queue.visible?.notice == notice)
        #expect(panel.isVisible)

        var updated = notice
        updated.title = "Microphone not allowed."
        fixture.host.post(updated)
        #expect(try fixture.visiblePanel() === panel)
        #expect(fixture.notices.queue.visible?.notice == updated)
        #expect(fixture.notices.queue.visible?.pausedRemaining == 0.5)
        #expect(fixture.notices.scheduledTimerCount == 0)
        owner.mouseExited(with: try hoverEvent(.mouseExited, panel: panel))
        #expect(fixture.notices.queue.visible?.deadline == 9.5)
        try #require(await eventually { clock.sleepers == 1 })
        clock.advance(by: .seconds(1))
        try #require(await eventually { fixture.notices.queue.visible == nil })
        #expect(fixture.notices.scheduledTimerCount == 0)
        #expect(!hosting.trackingAreas.contains { $0 === area })

        fixture.selectSurface(.island)
        fixture.host.post(notice)
        owner.mouseEntered(with: try hoverEvent(.mouseEntered, panel: panel))
        #expect(fixture.notices.queue.visible?.surface == .notch)
        #expect(fixture.notices.queue.visible?.deadline == 17.5)
    }

    private func hoverEvent(_ type: NSEvent.EventType, panel: FloatingBarPanel) throws -> NSEvent {
        try #require(
            NSEvent.enterExitEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }

    @Test func floatingCaptureKeepsItsDisplayThroughResizeAndDisplayLoss() throws {
        let displays = try BarDisplays()
        let fixture = BarFixture(displays: displays)
        defer { fixture.stop() }
        fixture.host.setStatusItemHidden(true)
        fixture.beginCapture()
        let panel = try fixture.visiblePanel()
        #expect(panel.frame.midX == displays.first.usableFrame.midX)
        let captureSize = panel.frame.size

        displays.pointAtSecond()
        fixture.setPresenting(true)
        #expect(panel.frame.size != captureSize)
        #expect(panel.frame.midX == displays.first.usableFrame.midX)

        displays.removeFirst()
        #expect(panel.frame.midX == displays.second.usableFrame.midX)
        displays.restoreFirst()
        fixture.setPresenting(false)
        #expect(panel.frame.midX == displays.second.usableFrame.midX)
        #expect(panel.frame.size == captureSize)
    }

    @Test func floatingNoticeKeepsItsDisplayThroughUpdatesAndReselectsForANewCard() throws {
        let displays = try BarDisplays()
        let fixture = BarFixture(displays: displays)
        defer { fixture.stop() }
        var notice = NoticeCatalog.b1()
        fixture.host.post(notice)
        let panel = try fixture.visiblePanel()
        #expect(panel.frame.midX == displays.first.usableFrame.midX)
        let noticeSize = panel.frame.size

        displays.pointAtSecond()
        notice.title = "Synthetic microphone is currently unavailable for the selected input device."
        notice.detail = "Choose another synthetic input device and try dictating again."
        fixture.host.post(notice)
        #expect(panel.frame.size.height > noticeSize.height)
        #expect(panel.frame.midX == displays.first.usableFrame.midX)

        displays.removeFirst()
        #expect(panel.frame.midX == displays.second.usableFrame.midX)
        displays.restoreFirst()
        notice.detail = nil
        fixture.host.post(notice)
        #expect(panel.frame.midX == displays.second.usableFrame.midX)

        fixture.notices.close()
        fixture.host.post(NoticeCatalog.b2(device: "Synthetic input"))
        #expect(try fixture.visiblePanel() === panel)
        #expect(panel.frame.midX == displays.first.usableFrame.midX)
    }

    @MainActor private final class BarDisplays {
        let first: FloatingBarPanel.Display
        let second: FloatingBarPanel.Display
        var screens: [FloatingBarPanel.Display]
        var pointer: CGPoint

        init() throws {
            var usable = try #require(NSScreen.main?.visibleFrame)
            // Even halves on any attached display: the panel sits on whole points, so a half's center must too.
            usable.size.width = (usable.width / 4).rounded(.down) * 4
            let halves = usable.divided(atDistance: usable.width / 2, from: .minXEdge)
            first = .init(id: 1, frame: halves.slice, usableFrame: halves.slice)
            second = .init(id: 2, frame: halves.remainder, usableFrame: halves.remainder)
            screens = [first, second]
            pointer = CGPoint(x: first.frame.midX, y: first.frame.midY)
        }

        func pointAtSecond() {
            pointer = CGPoint(x: second.frame.midX, y: second.frame.midY)
        }

        func removeFirst() {
            screens = [second]
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        }

        func restoreFirst() {
            screens = [first, second]
            pointer = CGPoint(x: first.frame.midX, y: first.frame.midY)
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        }
    }

    @Test(arguments: [true, false]) func noticeStaysOnItsOriginalSurfaceUntilTheNextDictation(onNotch: Bool) throws {
        let fixture = BarFixture()
        defer { fixture.stop() }
        let original: HaloSurface = onNotch ? .island : .floatingBar
        let next: HaloSurface = onNotch ? .floatingBar : .island
        fixture.selectSurface(original)
        fixture.host.post(NoticeCatalog.b2(device: "Synthetic input"))
        let shown = try #require(fixture.notices.queue.visible)
        let panel = onNotch ? nil : try fixture.visiblePanel()
        #expect(fixture.canvas.isShown == onNotch)

        fixture.selectSurface(next)
        #expect(fixture.notices.queue.visible == shown)
        #expect(fixture.canvas.isShown == onNotch)
        #expect(fixture.hasVisibleBar == !onNotch)
        if let panel { #expect(try fixture.visiblePanel() === panel) }

        fixture.canvas.afterCommit = { [weak fixture] in
            #expect(fixture?.hasVisibleBar == false)
        }
        fixture.beginCapture()
        #expect(fixture.notices.queue.visible == nil)
        #expect(fixture.canvas.isShown == !onNotch)
        #expect(fixture.hasVisibleBar == onNotch)
        #expect(fixture.bar.presentation == (onNotch ? .shows : .yieldsToIsland))
    }

    @Test func noticeAndCaptureCanEachSampleANewSurfaceBeforeTheNextSnapshot() throws {
        let fixture = BarFixture()
        defer { fixture.stop() }
        fixture.selectSurface(.island)
        fixture.notices.selectSurface = { .floatingBar }

        fixture.host.post(NoticeCatalog.b2(device: "Synthetic input"))
        #expect(fixture.notices.queue.visible?.surface == .floatingBar)
        #expect(!fixture.canvas.isShown)
        let panel = try fixture.visiblePanel()

        fixture.selectSurface(.floatingBar)
        fixture.beginCapture(surface: .island)
        #expect(fixture.notices.queue.visible == nil)
        #expect(fixture.canvas.isShown && !panel.isVisible)
    }

    @Test(arguments: [false, true]) func retainedBarButtonRequiresTheCurrentUnexpiredCard(repost: Bool) throws {
        let clock = TestClock()
        var calls = 0
        var effects = NoticeCenter.Effects()
        effects.chooseMicrophone = { calls += 1 }
        let fixture = BarFixture(noticeClock: clock, effects: effects)
        defer { fixture.stop() }
        fixture.selectSurface(.floatingBar)

        let notice = NoticeCatalog.b2(device: "Synthetic input")
        fixture.host.post(notice)
        let shown = try #require(fixture.notices.queue.visible)
        #expect(shown.surface == .floatingBar)
        let panel = try fixture.visiblePanel()
        let retained = try #require(panel.noticeAction)

        if repost {
            fixture.host.post(notice)
        } else {
            let deadline = try #require(shown.deadline)
            clock.advance(by: .seconds(deadline))
        }
        let current = try #require(fixture.notices.queue.visible)
        #expect(current.notice == notice)
        #expect((current.presentationID != shown.presentationID) == repost)
        retained()
        #expect(calls == 0)
        #expect(fixture.notices.queue.visible == current)

        if repost {
            let fresh = try #require(panel.noticeAction)
            fresh()
            #expect(calls == 1)
            #expect(fixture.notices.queue.visible == nil)
        }
    }

    @Test func losingTheNotchDisplayMovesTheNoticeAndResumesItsTimer() throws {
        let fixture = BarFixture()
        defer { fixture.stop() }
        fixture.selectSurface(.island)
        fixture.host.post(NoticeCatalog.b2(device: "Synthetic input"))
        fixture.notices.setHovering(true)
        let shown = try #require(fixture.notices.queue.visible)
        #expect(shown.pausedRemaining != nil)
        #expect(fixture.canvas.isShown)
        #expect(!fixture.hasVisibleBar)
        #expect(fixture.pointer.installed == 1)

        var snapshot = fixture.host.snapshot
        snapshot.metrics = nil
        fixture.host.update(snapshot)
        #expect(!fixture.canvas.isShown)
        #expect(fixture.pointer.installed == 0)
        let moved = try #require(fixture.notices.queue.visible)
        #expect(moved.notice == shown.notice && moved.shownAt == shown.shownAt)
        #expect(moved.surface == .floatingBar && moved.deadline != nil && moved.pausedRemaining == nil)
        #expect(try fixture.visiblePanel().isVisible)

        fixture.selectSurface(.island)
        #expect(!fixture.canvas.isShown && fixture.hasVisibleBar)
        #expect(fixture.notices.queue.visible == moved)
    }

    @Test func presentingReplacesTheVisibleCaptureWithOnlyTheHiddenItemIndicator() throws {
        let fixture = BarFixture()
        defer { fixture.stop() }
        fixture.host.setStatusItemHidden(true)
        fixture.beginCapture()
        let panel = try fixture.visiblePanel()
        let markSize = CGSize(width: 124, height: 36)
        #expect(panel.frame.size != markSize)
        #expect(!panel.ignoresMouseEvents)

        fixture.setPresenting(true)
        #expect(fixture.sizeAtPresentingAnnouncement == markSize)
        #expect(panel.isVisible && panel.frame.size == markSize && panel.ignoresMouseEvents)
        fixture.host.post(NoticeCatalog.b2(device: "Synthetic input"))
        #expect(fixture.notices.queue.visible == nil)
        #expect(panel.isVisible && panel.frame.size == markSize)
        fixture.host.setScreenSuppressed(true)
        #expect(!panel.isVisible && panel.ignoresMouseEvents)
    }

    @Test func freshSpaceDefersBackgroundNoticesWithoutPointerMovement() async throws {
        let clock = TestClock()
        let fixture = BarFixture(noticeClock: clock)
        let probe = FullScreenReads()
        let workspace = NotificationCenter()
        let link = fixture.liveLink(workspace: workspace, read: { await probe.read() })
        defer {
            probe.finish()
            link.host.setScreenSuppressed(true)
        }
        link.start()
        clock.advance(by: .seconds(2))
        try #require(await eventually { !probe.pending.isEmpty }, "must probe without a sensor reach")
        // Supersede the launch read while its normal-window result is still in flight.
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        fixture.notices.post(NoticeCatalog.h1())
        fixture.notices.post(NoticeCatalog.m2(modelID: "fixture", modelName: "Fixture"))
        #expect(fixture.notices.queue.visible == nil, "no unsolicited notice before classification")
        #expect(probe.pending.count == 1)
        probe.reply(.normalWindow)
        try #require(await eventually { !probe.pending.isEmpty }, "must classify the new Space")
        #expect(fixture.notices.queue.visible == nil, "the old normal-window result cannot admit a notice")
        probe.reply(.attributeTrue)
        try #require(await eventually { link.host.snapshot.fullScreen })
        #expect(fixture.notices.queue.visible == nil)
        fixture.notices.post(NoticeCatalog.b1())
        #expect(fixture.notices.queue.visible?.notice.row == .b1)
        fixture.notices.close()

        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try #require(await eventually { !probe.pending.isEmpty })
        probe.reply(.timeout)
        try #require(await eventually { !link.host.snapshot.fullScreen && link.host.snapshot.fullScreenUnconfirmed })
        clock.advance(by: .seconds(2))
        #expect(fixture.notices.queue.visible == nil, "a failed read is not a normal window")

        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try #require(await eventually { !probe.pending.isEmpty })
        clock.advance(by: .seconds(2))
        probe.reply(.normalWindow)
        try #require(await eventually { fixture.notices.queue.visible?.notice.row == .h1 })
    }

    @Test(arguments: [false, true], [false, true])
    func noTextFieldOnlyReportsActualDelivery(failFinish: Bool, failCopy: Bool) async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        await history.attach(
            DictationHistoryTests.StoreDouble(library.store, failFinish: failFinish ? .fileSystem : nil))
        let fixture = BarFixture(history: history.sink, noTextField: true, failCopy: failCopy)
        let link = fixture.liveLink(
            workspace: NotificationCenter(), keeps: { history.isKeeping },
            hasCommittedTranscript: { await history.hasCommittedTranscript(session: $0) }, read: { .normalWindow })
        defer { link.host.setScreenSuppressed(true) }
        link.start()
        fixture.dictation.startFromMenu()
        fixture.dictation.stop()

        try #require(await eventually { fixture.notices.queue.visible?.notice.sourceSessionID != nil })
        let notice = try #require(fixture.notices.queue.visible?.notice)
        let session = try #require(notice.sourceSessionID)
        await history.flush()
        let record = try await library.store.dictation(id: DictationHistory.key(session))
        #expect((record?.state == .done) == !failFinish)
        let words = try #require(fixture.dictation.lastTranscript?.text)
        #expect(fixture.copiedWords == (failCopy ? nil : words))
        if failCopy {
            // A rejected copy is `pasteboardRejected` whether or not the dictation was saved (add-app-notification-toasts
            // D13): the toast offers Paste and never claims the words were copied.
            #expect(notice.row == .pasteboardRejected)
            #expect(notice.action?.effect == .pasteLast)
            #expect(notice.detail?.contains("Copied") != true)
        } else if !failFinish {
            #expect(notice.row == .d2)
            #expect(notice.action?.effect == .openLastDictation)
        } else {
            #expect(notice.row == .d3)
            #expect(notice.action == nil)
        }
        try #require(await eventually { link.host.snapshot.lastTranscript?.sessionID == session })
        let expected =
            failCopy
            ? DialCatalog.Prefix.notInserted : (failFinish ? DialCatalog.Prefix.copied : DialCatalog.Prefix.saved)
        #expect(link.host.lastDictationInput?.status == .pasteable(prefix: expected))
    }

    @MainActor private final class PasteLog {
        var settled = 0
        var opened = 0
    }

    /// Counts the toasts the center shows.
    @MainActor private final class ToastLog: NoticeToastSink {
        private(set) var titles: [String] = []
        private var last: UUID?
        func setNotice(_ notice: NoticeQueue.Shown?, center: NoticeCenter) {
            guard let notice, notice.presentationID != last else { return }
            last = notice.presentationID
            titles.append(notice.notice.title)
        }
    }

    enum PasteSave: CaseIterable { case saved, off, writeFails, libraryClosed }

    private static func menuTools(openDictations: @escaping @MainActor () -> Void) -> StatusItemController.Tools {
        .init(
            microphone: { NSMenu() }, language: { NSMenu() }, listeningMode: { NSMenu() }, cleanUp: { false },
            toggleCleanUp: {}, aiEdit: { nil }, toggleAIEdit: { _ in }, openDictations: openDictations,
            showControlsAvailable: { false }, showControls: {}, hideState: { .shown }, setHideState: { _ in })
    }

    /// The store edition's paste notice shows three times on a Mac, also with history off by choice. A failed save says
    /// so every time, in one announced toast. The words stay ready for Paste Last each time (add-macos-testflight D3).
    @Test(arguments: PasteSave.allCases)
    func thePasteNoticeShowsThreeTimesAndAFailedSaveEveryTime(_ save: PasteSave) async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let historySettings = temporaryHistorySettings()
        if save == .off { historySettings.keep = .off }
        let history = DictationHistory(settings: historySettings, pausePlayback: {})
        if save != .libraryClosed {
            await history.attach(
                DictationHistoryTests.StoreDouble(library.store, failFinish: save == .writeFails ? .fileSystem : nil))
        }
        let fixture = BarFixture(history: history.sink, storePaste: true)
        let notices = fixture.notices
        let toasts = ToastLog()
        notices.toast = toasts
        let changes = await history.changes()
        let consumer = Task {
            await AppDelegate.consumeHistoryChanges(
                changes, store: library.store, recent: nil, reloadLibrary: {}, showRecovered: { _, _ in },
                showNotSaved: { id, full in notices.postToast(AppDelegate.notSavedToast(id: id, outOfSpace: full)) })
        }
        defer { consumer.cancel() }
        let settings = DictationSettings(defaults: NotchRig.scratchDefaults(), globe: { .doNothing })
        let log = PasteLog()
        let link = fixture.liveLink(
            workspace: NotificationCenter(),
            saveResult: { session in
                let result = await history.saveResult(session: session)
                log.settled += 1
                return result
            },
            showNotSaved: { session in
                notices.postToast(AppDelegate.notSavedToast(id: DictationHistory.key(session), outOfSpace: false))
            }, settings: settings, isAppStore: true, read: { .normalWindow })
        defer { link.host.setScreenSuppressed(true) }
        link.start()

        /// One dictation, and the toasts and announcements it brought.
        func paste() async throws -> (toasts: [String], announcements: Int) {
            let (settled, shown, spoken) = (log.settled, toasts.titles.count, fixture.noticeAnnouncements.count)
            fixture.dictation.startFromMenu()
            fixture.dictation.stop()
            try #require(await eventually { log.settled == settled + 1 })
            let session = try #require(fixture.dictation.lastOutcomeSessionID)
            #expect(fixture.dictation.lastOutcome == .inserted(.unverified))
            try #require(await eventually { notices.latestSession == session })
            let transcript = try #require(fixture.dictation.lastTranscript)
            #expect(transcript.sessionID == session)
            #expect(fixture.copiedWords == transcript.text)
            let menu = StatusItemTests.menu(.init(transcript: transcript))
            menu.tools = Self.menuTools(openDictations: { log.opened += 1 })
            menu.refreshTools()
            menu.menu.update()
            #expect(!menu.pasteItem.isHidden && menu.pasteItem.isEnabled)
            #expect(!menu.dictationsItem.isHidden && menu.dictationsItem.isEnabled)
            let opened = log.opened
            menu.menu.performActionForItem(at: menu.menu.index(of: menu.dictationsItem))
            #expect(log.opened == opened + 1)
            // Time for a second toast to arrive, if there were one.
            await history.flush()
            try await Task.sleep(for: .milliseconds(50))
            let result = (Array(toasts.titles.dropFirst(shown)), fixture.noticeAnnouncements.count - spoken)
            notices.close()
            return result
        }

        switch save {
        case .saved, .off:
            for count in 1...3 {
                #expect(try await paste() == (["Paste sent."], 1), "paste \(count)")
                #expect(settings.pasteNoticesShown == count)
            }
            #expect(try await paste() == ([], 0))
            #expect(settings.pasteNoticesShown == 3)
            settings.resetDictation()
            #expect(try await paste() == (["Paste sent."], 1))
        case .writeFails, .libraryClosed:
            for count in 1...4 {
                #expect(try await paste() == (["Couldn't save to Dictations."], 1), "paste \(count)")
            }
            #expect(settings.pasteNoticesShown == 0)
            settings.pasteNoticesShown = 3
            #expect(try await paste() == (["Couldn't save to Dictations."], 1))
        }
    }

    @Test(arguments: [NoticeQueue.Surface.notch, .floatingBar])
    func failedDictationNoticesDoNotExposeTheWords(surface: NoticeQueue.Surface) async throws {
        let privateWords = "Synthetic cobalt orchard phrase"
        let fixture = BarFixture(
            speech: ScriptedSpeech([.success(privateWords)]).transcriber, appNotAllowed: true)
        let presentation = IslandLiveLink.PresentationSource(
            host: fixture.host, metrics: .thisMac, surface: surface == .notch ? .island : .floatingBar)
        let link = fixture.liveLink(
            workspace: NotificationCenter(), presentationSource: presentation, read: { .normalWindow })
        defer {
            link.host.setScreenSuppressed(true)
            fixture.dictation.cancelFromMenu()
        }
        link.start()

        fixture.dictation.startFromMenu()
        fixture.dictation.stop()

        try #require(await eventually { fixture.notices.queue.visible?.notice.row == .d5 })
        let outcome = DictationOutcome.failed(.copiedInstead(.appNotAllowed, appName: "Notes"))
        #expect(fixture.dictation.lastOutcome == outcome)
        #expect(fixture.dictation.lastTranscript?.rawText == privateWords)
        let shown = try #require(fixture.notices.queue.visible)
        #expect(shown.surface == surface)

        let notice: HaloNotice
        let surfaceLabel: String
        switch surface {
        case .notch:
            let content = try #require(fixture.canvas.commits.last?.content)
            guard case .notice(let drawn) = content.body else {
                Issue.record("The notch did not draw the settled notice")
                return
            }
            notice = drawn
            surfaceLabel = content.accessibilityValue
        case .floatingBar:
            _ = try fixture.visiblePanel()
            let model = fixture.bar.renderedModel
            notice = try #require(model.notice)
            surfaceLabel = model.accessibilityLabel
        }
        #expect(notice.sourceSessionID == fixture.dictation.lastOutcomeSessionID)
        #expect(notice.title == "Halo can't type into Notes.")
        #expect(surfaceLabel.contains("Halo can't type into Notes."))
        let spoken = try #require(fixture.noticeAnnouncements.last)
        #expect(spoken.contains("Halo can't type into Notes."))

        let fields = [
            notice.title, notice.detail, notice.action?.verb, notice.action?.caption,
            notice.accessibilityTitle, notice.accessibilityDetail, surfaceLabel, notice.announce.text,
        ].compactMap { $0 }
        #expect(
            (fields + fixture.noticeAnnouncements).allSatisfy { !$0.localizedCaseInsensitiveContains(privateWords) })
    }

    @Test(arguments: [false, true])
    func dialCopyConfirmsOnlyAnAcceptedWrite(reject: Bool) async throws {
        let fixture = BarFixture(noTextField: true)
        let controller = fixture.dictation
        let settings = DictationSettings(defaults: NotchRig.scratchDefaults(), globe: { .doNothing })
        let tools = NotchTools(
            .init(
                actions: .init(
                    start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { controller.copyLast() }),
                settings: settings, cleanup: CleanupSettings(defaults: NotchRig.scratchDefaults()),
                lastTranscript: { controller.lastTranscript }))
        let link = fixture.liveLink(workspace: NotificationCenter(), perform: tools.perform, read: { .normalWindow })
        let host = link.host
        tools.host = host
        defer {
            host.setScreenSuppressed(true)
            fixture.stop()
        }
        controller.startFromMenu()
        controller.stop()
        try #require(await eventually { controller.lastOutcomeSessionID != nil })
        let session = try #require(controller.lastTranscript?.sessionID)
        let words = "Synthetic explicit dial copy"
        controller.replaceLastTranscript(id: session, text: words)
        #expect(fixture.copiedWords != words)
        fixture.rejectClipboardWrites = reject

        link.shortcutsChanged()
        var snapshot = host.snapshot
        snapshot.surface = .island
        snapshot.metrics = .thisMac
        snapshot.reduceMotion = true
        snapshot.state = .idle
        host.update(snapshot)
        host.showControls()
        try #require(host.committed == .dial(withText: true))
        host.dialKey(.right)
        try #require(host.committedContent?.focus == .slot(2))
        host.dialKey(.activate)

        #expect(fixture.copiedWords == (reject ? nil : words))
        guard case .dial(let dial)? = host.committedContent?.body else {
            Issue.record("Expected the mounted dial after Copy")
            return
        }
        #expect(dial.slots[2]?.symbol == (reject ? "doc.on.doc" : "checkmark"))
        #expect(dial.slots[2]?.label == (reject ? "Copy last dictation" : "Copied"))
        if !reject {
            fixture.rejectClipboardWrites = true
            host.dialKey(.activate)
            #expect(fixture.copiedWords == nil)
            guard case .dial(let retried)? = host.committedContent?.body else {
                Issue.record("Expected the mounted dial after a rejected repeat Copy")
                return
            }
            #expect(retried.slots[2]?.symbol == "doc.on.doc")
            #expect(retried.slots[2]?.label == "Copy last dictation")
        }
    }

    /// A voice command leaves the last dictation's hallmark, words and outcome on the notch, and only a failed one
    /// says why (add-voice-commands D2).
    @Test func aVoiceCommandLeavesNoTraceOnTheNotch() async throws {
        let fixture = BarFixture(
            speech: ScriptedSpeech([.success("Synthetic words"), .success("make a table"), .success("")]).transcriber,
            noTextField: true)
        let controller = fixture.dictation
        let presentation = IslandLiveLink.PresentationSource(
            host: fixture.host, metrics: .thisMac, surface: .floatingBar)
        let link = fixture.liveLink(
            workspace: NotificationCenter(), presentationSource: presentation, read: { .normalWindow })
        defer {
            link.host.setScreenSuppressed(true)
            fixture.stop()
        }
        link.start()
        controller.startListening()
        controller.startFromMenu()
        controller.stop()
        try #require(await eventually { link.host.snapshot.hallmark != nil })
        let dictation = try #require(controller.lastOutcomeSessionID)
        let hallmark = link.host.snapshot.hallmark
        let posted = fixture.noticeAnnouncements.count

        func command() async throws {
            fixture.keys.hold([.maskSecondaryFn, .maskControl])
            try #require(await eventually { controller.isCommand })
            try await Task.sleep(for: .milliseconds(350))
            fixture.keys.hold([])
        }

        var words: [String] = []
        controller.onCommand = { words.append($0.words) }
        try await command()
        try #require(await eventually { words == ["make a table"] && !controller.isCommand })
        link.shortcutsChanged()
        #expect(link.host.snapshot.hallmark == hallmark)
        #expect(link.host.snapshot.lastTranscript?.sessionID == dictation)
        #expect(controller.lastOutcomeSessionID == dictation)
        #expect(fixture.noticeAnnouncements.count == posted)

        try await command()
        try #require(await eventually { fixture.notices.queue.visible?.notice.row == .d12 })
        link.shortcutsChanged()
        #expect(link.host.snapshot.hallmark == hallmark)
        #expect(controller.lastOutcomeSessionID == dictation)
    }

    /// A newer command began while an older one was still being recognized, and the older one heard nothing. It is no
    /// dictation either, so the last dictation keeps its hallmark and its notices (add-voice-commands build note 102).
    @Test func anOlderCommandThatFailsAfterANewerOneBeganIsNoDictation() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        var speech = ScriptedSpeech([.success("Synthetic words"), .success(""), .success("make a table")]).transcriber
        let finish = speech.finish
        // Only the reply with nothing in it, the older command's, waits.
        speech.finish = { session in
            let transcript = try await finish(session)
            if transcript.text.isEmpty { for await _ in gate { break } }
            return transcript
        }
        let fixture = BarFixture(speech: speech, noTextField: true)
        let controller = fixture.dictation
        let link = fixture.liveLink(
            workspace: NotificationCenter(),
            presentationSource: .init(host: fixture.host, metrics: .thisMac, surface: .floatingBar),
            read: { .normalWindow })
        defer {
            open.finish()
            link.host.setScreenSuppressed(true)
            fixture.stop()
        }
        link.start()
        controller.startListening()
        controller.startFromMenu()
        controller.stop()
        try #require(await eventually { link.host.snapshot.hallmark != nil })
        let dictation = try #require(controller.lastOutcomeSessionID)
        let hallmark = link.host.snapshot.hallmark
        try #require(await eventually { fixture.notices.latestSession == dictation })

        var words: [String] = []
        controller.onCommand = { words.append($0.words) }
        fixture.keys.hold([.maskSecondaryFn, .maskControl])
        try #require(await eventually { controller.commandIDs.count == 1 })
        // Longer than the shortest hold, so each release ends a command.
        try await Task.sleep(for: .milliseconds(350))
        fixture.keys.hold([])
        fixture.keys.hold([.maskSecondaryFn, .maskControl])
        try #require(await eventually { controller.commandIDs.count == 2 })
        open.finish()
        try await Task.sleep(for: .milliseconds(350))
        fixture.keys.hold([])
        try #require(await eventually { words == ["make a table"] && !controller.isCommand })
        try #require(await eventually { fixture.notices.queue.visible?.notice.row == .d12 })
        link.shortcutsChanged()
        #expect(link.host.snapshot.hallmark == hallmark)
        #expect(fixture.notices.latestSession == dictation)
        #expect(controller.lastOutcomeSessionID == dictation)
    }

    /// A dictation refused at a password field never becomes the last transcript, so the dial has no words of it, and
    /// the dictation before it stays pasteable (fix-secure-field-history D4).
    @Test func passwordFieldWordsNeverReachTheDial() async throws {
        let ordinaryWords = "Synthetic ordinary words"
        let speech = ScriptedSpeech([
            .success("Synthetic cobalt orchard phrase"), .success(""), .success(ordinaryWords),
            .success("Synthetic cobalt meadow phrase"), .success("New words"),
        ])
        let focus = PasswordOnRelease()
        let fixture = BarFixture(speech: speech.transcriber, noTextField: true, focus: focus)
        let controller = fixture.dictation
        let settings = DictationSettings(defaults: NotchRig.scratchDefaults(), globe: { .doNothing })
        let tools = NotchTools(
            .init(
                actions: .init(
                    start: {}, stop: {}, togglePause: {}, pasteLast: {},
                    copyLast: { controller.copyLast() }, copyLastAsSpoken: { controller.copyLast(asSpoken: true) }),
                settings: settings, cleanup: CleanupSettings(defaults: NotchRig.scratchDefaults()),
                lastTranscript: { controller.lastTranscript }))
        let link = fixture.liveLink(workspace: NotificationCenter(), perform: tools.perform, read: { .normalWindow })
        let host = link.host
        tools.host = host
        defer {
            host.setScreenSuppressed(true)
            fixture.stop()
        }

        func dictate(towardAPasswordField: Bool = false) async throws -> UUID {
            let previous = controller.lastOutcomeSessionID
            let reads = focus.reads
            controller.startFromMenu()
            try #require(await eventually { focus.reads == reads + 1 })
            focus.password = towardAPasswordField
            controller.stop()
            try #require(await eventually { controller.lastOutcomeSessionID != previous })
            focus.password = false
            return try #require(controller.lastOutcomeSessionID)
        }

        func openDial() {
            link.shortcutsChanged()
            var snapshot = host.snapshot
            snapshot.surface = .island
            snapshot.metrics = .thisMac
            snapshot.reduceMotion = true
            snapshot.state = .idle
            host.update(snapshot)
            host.showControls()
        }

        let refused = DictationOutcome.failed(.notInserted(.secureField, appName: "Notes"))
        let spokenTitle = "Copy Last Transcript as Spoken"
        let secure = try await dictate(towardAPasswordField: true)
        try #require(controller.lastOutcome == refused)
        #expect(controller.lastTranscript == nil)
        openDial()
        #expect(host.committed == .dial(withText: false))
        #expect(host.lastDictationInput?.status == .passwordField)
        #expect(host.committedContent?.accessibilityValue == DialCatalog.Prefix.passwordField)
        host.dialKey(.close)

        let empty = try await dictate()
        try #require(empty != secure && controller.lastOutcome == .failed(.nothingHeard))
        #expect(controller.lastTranscript == nil)
        openDial()
        #expect(host.committed == .dial(withText: false))
        guard case .dial(let hiddenDial)? = host.committedContent?.body else {
            Issue.record("Expected the short dial")
            return
        }
        #expect(hiddenDial.text == nil)
        #expect(hiddenDial.hallmark == nil)
        #expect(hiddenDial.slots[1...3].allSatisfy { $0 == nil })
        #expect(tools.moreMenu().item(withTitle: spokenTitle) == nil)
        host.perform(.copyLast, transcriptSession: secure)
        #expect(fixture.copiedWords == nil)
        host.dialKey(.close)

        let ordinary = try await dictate()
        try #require(controller.lastTranscript?.sessionID == ordinary)
        controller.replaceLastTranscript(id: ordinary, text: "Cleaned ordinary words")
        openDial()
        #expect(host.committed == .dial(withText: true))
        try #require(host.lastDictationInput?.mayBePasted == true)
        guard case .dial(let ordinaryDial)? = host.committedContent?.body else {
            Issue.record("Expected the full dial")
            return
        }
        #expect(ordinaryDial.text == "Cleaned ordinary words")
        let copy = try #require(ordinaryDial.slots[2])
        host.dialKey(.right)
        try #require(host.committedContent?.focus == .slot(2))
        host.dialKey(.activate)
        #expect(fixture.copiedWords == "Cleaned ordinary words")
        let ordinaryMenu = tools.moreMenu()
        let spoken = try #require(ordinaryMenu.item(withTitle: spokenTitle))
        let action = try #require(spoken.action)
        #expect(NSApp.sendAction(action, to: spoken.target, from: spoken))
        #expect(fixture.copiedWords == ordinaryWords)

        host.dialKey(.close)
        let second = try await dictate(towardAPasswordField: true)
        try #require(second != ordinary && controller.lastOutcome == refused)
        #expect(controller.lastTranscript?.sessionID == ordinary)
        openDial()
        #expect(host.committed == .dial(withText: true))
        #expect(host.lastDictationInput?.status == .pasteable(prefix: nil))
        guard case .dial(let keptDial)? = host.committedContent?.body else {
            Issue.record("Expected the full dial")
            return
        }
        #expect(keptDial.text == "Cleaned ordinary words")
        #expect(host.canUseTranscript(ordinary))
        host.dialKey(.right)
        try #require(host.committedContent?.focus == .slot(2))

        let newer = try await dictate()  // Deliberately leave the ordinary dial mounted with its old session.
        controller.replaceLastTranscript(id: newer, text: "Newer cleaned words")
        let clipboard = fixture.copiedWords
        host.dialKey(.activate)
        #expect(fixture.copiedWords == clipboard)
        host.perform(copy.action, transcriptSession: ordinary)
        #expect(fixture.copiedWords == clipboard)
        #expect(NSApp.sendAction(action, to: spoken.target, from: spoken))
        #expect(fixture.copiedWords == clipboard)
    }

    @Test func pasteAndCopyCaptionsFollowLiveShortcutChanges() async throws {
        let fixture = BarFixture(noTextField: true)
        let shortcuts = CaptionShortcuts()
        let link = fixture.liveLink(
            workspace: NotificationCenter(),
            shortcuts: ShortcutLookup(menuKey: { shortcuts.keys[$0] }, chord: { _ in nil }),
            read: { .normalWindow })
        let rig = NotchRig()
        defer {
            fixture.stop()
            rig.host.setScreenSuppressed(true)
        }
        fixture.dictation.startFromMenu()
        fixture.dictation.stop()
        try #require(
            await eventually { fixture.dictation.lastOutcome != nil && fixture.dictation.lastTranscript != nil })

        func refreshDial() {
            link.shortcutsChanged()
            var snapshot = link.host.snapshot
            // Feed the live inputs to a notch regardless of the test host's actual displays.
            snapshot.surface = .island
            snapshot.metrics = rig.metrics
            snapshot.reduceMotion = true
            rig.host.update(snapshot)
        }

        refreshDial()
        rig.host.showControls()
        #expect(rig.canvas.commits.last?.content.captionSlot?.id == .paste)
        #expect(rig.canvas.commits.last?.content.captionSlot?.chord == "⌥⇧⌘P")
        rig.host.dialKey(.right)
        #expect(rig.canvas.commits.last?.content.captionSlot?.id == .copy)
        #expect(rig.canvas.commits.last?.content.captionSlot?.chord == "⌃⇧⌘Space")

        shortcuts.keys.removeAll()
        refreshDial()
        #expect(rig.canvas.commits.last?.content.captionSlot?.id == .copy)
        #expect(rig.canvas.commits.last?.content.captionSlot?.chord == nil)
        rig.host.dialKey(.left)
        #expect(rig.canvas.commits.last?.content.captionSlot?.id == .paste)
        #expect(rig.canvas.commits.last?.content.captionSlot?.chord == nil)
    }

    @MainActor private final class CaptionShortcuts {
        var keys: [ShortcutAction: MenuKeyEquivalent] = [
            .pasteLastTranscript: .init(keyEquivalent: "p", modifierMask: [.option, .shift, .command]),
            .copyLastTranscript: .init(keyEquivalent: " ", modifierMask: [.control, .shift, .command]),
        ]
    }

    @Test func liveSilenceReportsOnceAtTwoPointFiveSecondsPerListeningStretch() async throws {
        let clock = TestClock()
        let announcements = PresentationAnnouncement()
        var noInputCount = 0
        announcements.record = { if $0.hasPrefix("No microphone input from ") { noInputCount += 1 } }
        let fixture = BarFixture(captureAnnouncements: announcements)
        let link = fixture.liveLink(
            workspace: NotificationCenter(), silenceClock: SilenceClock(clock: clock), read: { .normalWindow })
        defer {
            fixture.dictation.cancelFromMenu()
            link.host.setScreenSuppressed(true)
        }
        link.start()
        fixture.dictation.startFromMenu()
        try #require(await eventually { clock.sleepers == 1 })

        var meter = CaptureMeter()
        let quiet = [Float](repeating: 0, count: 160)
        func sample(_ seconds: Double) {
            fixture.capture.meterReading = meter.process(samples: quiet, durationSeconds: seconds)
        }
        func poll(after duration: Duration = .milliseconds(250)) async throws {
            clock.advance(by: duration)
            try #require(await eventually { clock.sleepers == 1 })
        }
        func qualifySilence(previousCount: Int) async throws {
            for _ in 0..<9 {
                sample(0.25)
                try await poll()
            }
            sample(0.24)
            clock.advance(by: .milliseconds(240))
            #expect(noInputCount == previousCount)
            sample(0.01)
            try await poll(after: .milliseconds(10))
            #expect(noInputCount == previousCount + 1)
        }

        try await qualifySilence(previousCount: 0)
        for _ in 0..<10 { try await poll() }
        #expect(noInputCount == 1)

        fixture.dictation.togglePause()
        try #require(await eventually { clock.sleepers == 0 && link.host.capture == .paused })
        clock.advance(by: .seconds(5))
        #expect(noInputCount == 1)

        // Another capture client can keep the shared meter at digital silence through Pause and Resume.
        fixture.dictation.togglePause()
        try #require(await eventually { clock.sleepers == 1 && link.host.capture == .listening })
        for _ in 0..<9 { try await poll() }
        clock.advance(by: .milliseconds(240))
        #expect(noInputCount == 1)
        try await poll(after: .milliseconds(10))
        #expect(noInputCount == 2)

        fixture.capture.meterReading = meter.process(samples: [Float](repeating: 1, count: 160), durationSeconds: 0.25)
        try await poll()
        meter.reset()
        try await qualifySilence(previousCount: 2)
        try await poll()
        #expect(noInputCount == 3)
    }

    @Test func sessionEscapeClosesTheCapturingDialBeforeCancelling() throws {
        let fixture = BarFixture()
        let controller = fixture.dictation
        let rig = NotchRig(dialPinned: { controller.setDialPinned($0) })
        controller.onDialKey = { [weak host = rig.host] key in host?.dialKey(key) }
        defer {
            rig.host.setScreenSuppressed(true)
            fixture.stop()
        }
        controller.startFromMenu()
        guard case .listening(.toggle, let session) = controller.state else {
            Issue.record("Expected a listening toggle dictation")
            return
        }
        rig.update { $0.state = controller.state }
        rig.host.showControls()
        try #require(rig.host.committed == .capturingDial)
        try #require(rig.host.pinned)

        try #require(fixture.sessionKeys.press(.escape))
        #expect(!rig.host.pinned)
        #expect(rig.host.committed == .compactCapture(hovered: false))
        #expect(controller.state == .listening(.toggle, sessionID: session))
        #expect(controller.lastOutcome == nil)

        try #require(fixture.sessionKeys.press(.escape))
        #expect(controller.lastOutcome == .cancelled)
        #expect(controller.lastOutcomeSessionID == session)
    }

    private struct SilenceClock: InsertionClock {
        let clock: TestClock
        var now: Duration { clock.now.offset }
        func sleep(for duration: Duration) async { try? await clock.sleep(for: duration) }
    }

    enum RetryAudio: CaseIterable, Sendable {
        case missing, unreadable, readable
    }

    @Test(arguments: RetryAudio.allCases)
    func transcriptionFailureOffersRetryOnlyForCommittedReadableAudio(audio: RetryAudio) async throws {
        let library = try await TemporaryStore()
        defer { library.remove() }
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let journal = DictationHistoryTests.StoreDouble(library.store, failAppend: audio == .missing) { id in
            guard audio == .unreadable else { return }
            let record = try await library.store.dictation(id: DictationHistory.key(id))
            let recording = try #require(record?.recordingID)
            try Data().write(to: library.root.appending(path: "Audio/\(recording).haloaudio"))
        }
        await history.attach(journal)
        let effects = NoticeCenterTests.EffectLog()
        let fixture = BarFixture(
            history: history.sink, speech: ScriptedSpeech([.failure(.invalidAudio)]).transcriber,
            effects: effects.effects)
        let link = fixture.liveLink(
            workspace: NotificationCenter(), keeps: { history.isKeeping },
            hasRetryAudio: { await history.hasRetryAudio(session: $0) }, read: { .normalWindow })
        defer {
            fixture.dictation.cancelFromMenu()
            link.host.setScreenSuppressed(true)
        }
        link.start()
        fixture.dictation.startFromMenu()
        fixture.dictation.stop()

        try #require(await eventually { fixture.notices.queue.visible?.notice.sourceSessionID != nil })
        let notice = try #require(fixture.notices.queue.visible?.notice)
        let session = try #require(notice.sourceSessionID)
        await history.flush()
        let record = try await library.store.dictation(id: DictationHistory.key(session))
        if audio == .missing {
            #expect(record == nil)
        } else {
            #expect(record?.state == .untranscribed)
            #expect(record?.hasAudio == true)
            let recording = try #require(record?.recordingID)
            let samples = try? await library.store.readSamples(recordingID: recording)
            #expect((samples?.isEmpty == false) == (audio == .readable))
        }
        #expect(notice.row == (audio == .readable ? .d10 : .d11))
        #expect(notice.action?.effect == (audio == .readable ? .retryTranscription : nil))
        if audio != .readable {
            await fixture.notices.retry(session: session)
            #expect(effects.calls.isEmpty)
        }
    }

    private struct NoFocusedElement: AccessibilityClient {
        var read = FocusRead.noFocusedElement
        func focusedTarget(pid: pid_t) async -> FocusRead { read }
        func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool {
            false
        }
        func readBack(token: ElementToken) async -> TextState? { nil }
        func readRole(pid: pid_t) async {}
        func caretContext(token: ElementToken) async -> CaretContext? { nil }
        func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead {
            .empty
        }
        func selectedText(token: ElementToken) async -> String? { nil }
    }

    /// No text field, or a password field while `password` is set. `reads` counts the target reads.
    private final class PasswordOnRelease: AccessibilityClient {
        private let state = Mutex((password: false, reads: 0))
        var password: Bool {
            get { state.withLock { $0.password } }
            set { state.withLock { $0.password = newValue } }
        }
        var reads: Int { state.withLock { $0.reads } }

        func focusedTarget(pid: pid_t) -> FocusRead {
            let password = state.withLock { state in
                state.reads += 1
                return state.password
            }
            guard password else { return .noFocusedElement }
            return .focused(
                FocusedElement(
                    token: ElementToken(rawValue: 1), window: nil, role: "AXTextField", subrole: "AXSecureTextField",
                    selectedTextSettable: true, hasWebAreaAncestor: false))
        }

        func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) -> Bool { false }
        func readBack(token: ElementToken) -> TextState? { nil }
        func readRole(pid: pid_t) {}
        func caretContext(token: ElementToken) -> CaretContext? { nil }
        func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) -> ContextRead {
            .empty
        }
        func selectedText(token: ElementToken) -> String? { nil }
    }

    private final class SwitchablePasteboard: PasteboardStore {
        let board: NSPasteboard
        var rejectsWrites = false
        init(_ board: NSPasteboard) { self.board = board }
        var changeCount: Int { board.changeCount }
        var accessBehavior: NSPasteboard.AccessBehavior { board.accessBehavior }
        func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
            board.prepareForNewContents(with: options)
        }
        func clearContents() -> Int { board.clearContents() }
        func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
            !rejectsWrites && board.writeObjects(objects)
        }
    }

    @MainActor private final class FullScreenReads {
        private(set) var pending: [CheckedContinuation<IslandFullScreenFact, Never>] = []
        private var finished = false

        func read() async -> IslandFullScreenFact {
            guard !finished else { return .timeout }
            return await withCheckedContinuation { pending.append($0) }
        }

        func reply(_ fact: IslandFullScreenFact) {
            pending.removeFirst().resume(returning: fact)
        }

        func finish() {
            finished = true
            while !pending.isEmpty { reply(.timeout) }
        }
    }

    /// Fn and the modifiers held with it, for the gestures that need real key events.
    private final class HeldKeys: KeyEventSource {
        let events: AsyncStream<KeyEvent>
        private let continuation: AsyncStream<KeyEvent>.Continuation
        private let flags = Mutex(CGEventFlags())

        init() { (events, continuation) = AsyncStream.makeStream(of: KeyEvent.self) }

        func hold(_ flags: CGEventFlags) {
            self.flags.withLock { $0 = flags }
            continuation.yield(
                .flags(keyCode: CGKeyCode(kVK_Function), flags: flags, machTime: mach_absolute_time()))
        }

        func start() throws {}
        func stop() {}
        func startKeyTap() {}
        func stopKeyTap() {}
        func currentFlags() -> CGEventFlags { flags.withLock { $0 } }
    }

    @MainActor private final class BarFixture {
        let bar: FloatingBarController
        let host: IslandHost
        let notices: NoticeCenter
        let dictation: DictationController
        let capture = OnboardingModelTests.FakeCapture()
        let sessionKeys = FixtureSessionKeys()
        let keys = HeldKeys()
        let canvas = FakeNotchCanvas()
        let pointer = NotchTestPointer()
        private let pasteboard = NSPasteboard.withUniqueName()
        private let destination: SwitchablePasteboard
        var rejectClipboardWrites: Bool {
            get { destination.rejectsWrites }
            set { destination.rejectsWrites = newValue }
        }
        var copiedWords: String? { pasteboard.string(forType: .string) }
        private weak var panel: FloatingBarPanel?
        private(set) var noticeAnnouncements: [String] = []
        var visibilityAtPresentingAnnouncement: Bool?
        var sizeAtPresentingAnnouncement: CGSize?

        init(
            noticeClock: TestClock? = nil, displays: BarDisplays? = nil,
            history: DictationHistorySink = .none, speech: DictationTranscriber? = nil,
            effects: NoticeCenter.Effects = .init(), noTextField: Bool = false, failCopy: Bool = false,
            captureAnnouncements: PresentationAnnouncement? = nil, appNotAllowed: Bool = false,
            focus: (any AccessibilityClient)? = nil, storePaste: Bool = false
        ) {
            let defaults = NotchRig.scratchDefaults()
            let clock = SystemInsertionClock()
            let accessibility: any AccessibilityClient
            if let focus {
                accessibility = focus
            } else if noTextField || appNotAllowed || storePaste {
                accessibility = NoFocusedElement(read: storePaste ? .unreadable : .noFocusedElement)
            } else {
                accessibility = LiveAccessibilityClient()
            }
            let scope: @MainActor @Sendable () -> ControlScope = {
                appNotAllowed ? .chosenAppsOnly : (noTextField || storePaste ? .full : .notGranted)
            }
            let destination = SwitchablePasteboard(pasteboard)
            destination.rejectsWrites = failCopy
            self.destination = destination
            let sessionKeys = sessionKeys
            var pasteGate: (@MainActor (pid_t) -> Bool)?
            if storePaste { pasteGate = { _ in true } }
            let inserter = TextInserter(
                accessibility: accessibility, pasteboard: PasteboardWriter(pasteboard: destination, sourceBundleID: ""),
                snapshotter: ClipboardSnapshotter(name: pasteboard.name),
                // The store route reaches the poster, which must not press a real key.
                poster: storePaste ? KeyPoster(flags: { [] }, post: { _, _ in }) : KeyPoster(), clock: clock,
                scope: scope, trusted: { _ in storePaste }, pasteKey: { storePaste ? 9 : nil },
                inputMode: { storePaste }, pasteGate: pasteGate)
            dictation = DictationController(
                .init(
                    source: keys,
                    hotkeys: { press in
                        sessionKeys.onPress = press
                        return sessionKeys
                    },
                    shortcuts: .fixed(),
                    settings: DictationSettings(defaults: defaults, globe: { .doNothing }),
                    capture: capture, microphoneAccess: { .granted },
                    inputs: { InputEnvironment(defaultInput: nil, devices: [], lidClosed: false) },
                    transcriber: speech
                        ?? DictationTranscriber(
                            prewarm: { _, _ in }, begin: { _ in .ultra }, append: { _, _ in },
                            finish: { _ in historyTranscript("Synthetic words") }, cancel: { _ in }),
                    cleaner: .passThrough, cleanupSettings: CleanupSettings(defaults: defaults), lowPower: { false },
                    inserter: inserter, accessibility: accessibility, scope: scope, trusted: { _ in false },
                    frontmost: {
                        guard noTextField || appNotAllowed || storePaste else { return nil }
                        return FrontmostApp(pid: 501, bundleID: "com.apple.Notes", name: "Notes", bundleURL: nil)
                    }, isActive: { false }, voiceOverRunning: { false },
                    announcer: DictationAnnouncer(
                        post: { captureAnnouncements?.record($0.text) }, playTone: {},
                        isVoiceOverEnabled: { false }, isHeadphones: { false },
                        setting: { .headphonesElseTone }, clock: clock), clock: clock, history: history,
                    personalization: PersonalizationSettings(defaults: defaults),
                    commonWords: rareWords()))
            let announcement = PresentationAnnouncement()
            var deps = NoticeCenter.Dependencies()
            deps.defaults = defaults
            deps.announce = { value in announcement.record(value.text) }
            deps.idleSeconds = { 0 }
            deps.effects = effects
            if let noticeClock {
                let start = noticeClock.now
                deps.clock = {
                    let offset = start.duration(to: noticeClock.now).components
                    return Double(offset.seconds) + Double(offset.attoseconds) / 1e18
                }
                deps.sleep = { try await noticeClock.sleep(for: $0) }
            }
            notices = NoticeCenter(deps)
            if let displays {
                bar = FloatingBarController(
                    dictation: dictation, notices: notices,
                    displays: { displays.screens }, pointer: { displays.pointer })
            } else {
                bar = FloatingBarController(dictation: dictation, notices: notices)
            }
            notices.bar = bar
            let canvas = canvas
            var island = IslandHost.Dependencies(
                makeCanvas: { _, _ in canvas }, bar: bar, status: nil, notices: notices)
            island.pointer = pointer.provider
            island.monitors = pointer.monitors
            host = IslandHost(island)
            host.update(IslandHost.Snapshot())
            announcement.record = { [weak self] text in
                guard let self else { return }
                self.noticeAnnouncements.append(text)
                guard text == IslandHost.presentingOn else { return }
                self.visibilityAtPresentingAnnouncement = self.panel?.isVisible
                self.sizeAtPresentingAnnouncement = self.panel?.frame.size
            }
        }

        func liveLink(
            workspace: NotificationCenter, keeps: @escaping @MainActor () -> Bool = { false },
            shortcuts: ShortcutLookup = .fixed(),
            hasRetryAudio: @escaping @MainActor (UUID) async -> Bool = { _ in false },
            hasCommittedTranscript: @escaping @MainActor (UUID) async -> Bool = { _ in false },
            saveResult: @escaping @MainActor (UUID) async -> DictationHistory.SaveResult = { _ in .saved },
            showNotSaved: @escaping @MainActor (UUID) -> Void = { _ in },
            silenceClock: any InsertionClock = SystemInsertionClock(),
            perform: @escaping @MainActor (DialAction) -> Bool = { _ in false },
            presentationSource: IslandLiveLink.PresentationSource? = nil,
            settings: DictationSettings? = nil, isAppStore: Bool = false,
            screen: IslandScreenAvailability.Live = .init(),
            read: @escaping @MainActor () async -> IslandFullScreenFact
        ) -> IslandLiveLink {
            let settings = settings ?? DictationSettings(defaults: NotchRig.scratchDefaults(), globe: { .doNothing })
            settings.showHaloIn = HaloSurfacePreference.floatingBar.rawValue
            return IslandLiveLink(
                .init(
                    controller: dictation, settings: settings, bar: bar, status: nil,
                    speech: { nil }, keepsDictations: keeps, shortcuts: shortcuts, perform: perform,
                    notices: notices, hasRetryAudio: hasRetryAudio, hasCommittedTranscript: hasCommittedTranscript,
                    saveResult: saveResult, showNotSaved: showNotSaved,
                    isAppStore: isAppStore, silenceClock: silenceClock, microphoneAllowed: { true }),
                fullScreenSource: .init(workspace: workspace, read: read, live: screen),
                presentationSource: presentationSource)
        }

        private var visibleBar: FloatingBarPanel? {
            NSApp.windows.compactMap { $0 as? FloatingBarPanel }.first { $0.isVisible }
        }

        var hasVisibleBar: Bool { visibleBar != nil }

        func visiblePanel() throws -> FloatingBarPanel {
            let visible = try #require(visibleBar)
            panel = visible
            return visible
        }

        func selectSurface(_ surface: HaloSurface) {
            var snapshot = host.snapshot
            snapshot.metrics = .thisMac
            snapshot.surface = surface
            host.update(snapshot)
        }

        func beginCapture(surface: HaloSurface? = nil) {
            host.hotkey(modelCold: false, microphoneReady: true, appName: nil, surface: surface)
            dictation.startFromMenu()
            var snapshot = host.snapshot
            snapshot.state = dictation.state
            host.update(snapshot)
            bar.start()
        }

        func setPresenting(_ on: Bool) {
            var snapshot = host.snapshot
            snapshot.hide = on ? .hiddenWhilePresenting : .shown
            host.update(snapshot)
        }

        func stop() {
            host.setScreenSuppressed(true)
            dictation.cancelFromMenu()
        }

        final class FixtureSessionKeys: HotkeyRegistering {
            private var registered: Set<SessionHotkey> = []
            var onPress: (@MainActor (SessionHotkey) -> Void)?

            func register(_ key: SessionHotkey) -> Bool {
                registered.insert(key)
                return true
            }

            func unregister(_ key: SessionHotkey) { registered.remove(key) }

            func press(_ key: SessionHotkey) -> Bool {
                guard registered.contains(key), let onPress else { return false }
                onPress(key)
                return true
            }
        }
    }

    @MainActor private final class PresentationAnnouncement {
        var record: (String) -> Void = { _ in }
    }

    @Test func presentingOnDrawsNothingAndCommitsNoFrame() async {
        let rig = NotchRig()
        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        #expect(rig.canvas.isShown)
        let commits = rig.canvas.commits.count
        rig.update { $0.hide = .hiddenWhilePresenting }
        #expect(rig.canvas.commits.count == commits)
        #expect(!rig.canvas.isShown)
        #expect(rig.canvas.orderOuts >= 1)
        #expect(!rig.canvas.sensorActive)
        #expect(rig.bar.presentation == .presenting)
        #expect(rig.status.badged)
        #expect(rig.announcements.texts.last == IslandHost.presentingOn)
        #expect(rig.announcements.texts.filter { $0 == IslandHost.presentingOn }.count == 1)
    }

    @Test func p0WhilePresentingReachesOnlyTheNoticeLine() {
        let rig = NotchRig()
        rig.update { $0.hide = .hiddenWhilePresenting }
        let commits = rig.canvas.commits.count
        let b1 = NoticeCatalog.b1()
        rig.host.post(b1)
        #expect(rig.canvas.commits.count == commits)
        #expect(!rig.canvas.isShown)
        #expect(rig.status.noticeLine == NoticeMapping.line(b1))
        // B1's home is Halo Needs Attention, which the status item shows; the menu line keeps its text.
        #expect(b1.home == .attention)
    }

    @Test func presentingOffDrawsC2AndAnnouncesOnce() async {
        let rig = NotchRig()
        rig.update { $0.hide = .hiddenWhilePresenting }
        rig.update { $0.hide = .shown }
        #expect(!rig.status.badged)
        #expect(rig.canvas.isShown)
        #expect(rig.host.queue.visible?.notice.row == .c2)
        if case .compactNotice = rig.host.committed {
        } else {
            Issue.record("C2 is not drawn at the notch: \(String(describing: rig.host.committed))")
        }
        #expect(rig.announcements.texts.filter { $0 == IslandHost.presentingOff }.count == 1)
    }

    @Test func badgedImageIsATemplateOfTheSameSize() throws {
        let base = NSImage(size: CGSize(width: 18, height: 18))
        let badged = StatusItemController.presentingBadge(base)
        #expect(badged.isTemplate)
        #expect(badged.size == base.size)
    }

    @Test func hiddenStatusItemCarriesTheFullMenuAndHomes() {
        let titles = StatusItemController.Menu().menu.items.map(\.title)
        #expect(titles.contains("Settings…"))
        #expect(titles.contains("Quit Halo"))
        #expect(
            StatusItemPlacement.fallback(for: NoticeCatalog.d1(app: "Notes"), statusItemHidden: true) == .dictations)
        #expect(StatusItemPlacement.fallback(for: NoticeCatalog.h1(), statusItemHidden: true) == .mainWindow)
    }

    @Test func captureWhilePresentingWithHiddenItemShowsOnlyTheLiveMark() throws {
        let rig = NotchRig()
        rig.host.setStatusItemHidden(true)
        rig.update { $0.hide = .hiddenWhilePresenting }
        rig.update { $0.state = .listening(.pushToTalk, sessionID: Self.session) }
        let presentation = try #require(rig.bar.presentation)
        #expect(presentation == .captureOnly)
        #expect(!rig.canvas.isShown)

        let state = rig.host.snapshot.state
        let start = Date(timeIntervalSinceReferenceDate: 10)
        let later = start.addingTimeInterval(8)
        let ordinary = FloatingBarStateMap.input(
            state, presentation: .shows, levelDBFS: -30, reduceMotion: false, at: start)
        let indicator = FloatingBarStateMap.input(
            state, presentation: presentation, levelDBFS: -30, reduceMotion: false, at: later)
        let listening = FloatingBarReducer.step(.hidden, ordinary)
        let markOnly = FloatingBarReducer.step(listening, indicator)

        #expect(markOnly.fill == 0.5)
        #expect(markOnly.size == CGSize(width: 124, height: 36))
        #expect(markOnly.accessibilityLabel == "Listening")
        #expect(markOnly.visibleLabel == nil)
        #expect(!markOnly.showsTimer(at: later))
        #expect(!markOnly.showsPause(hovering: true))
        #expect(!markOnly.showsHide(hovering: true))

        let normalAgain = FloatingBarStateMap.input(
            state, presentation: .shows, levelDBFS: -30, reduceMotion: false, at: later)
        let restored = FloatingBarReducer.step(markOnly, normalAgain)
        #expect(restored.showsTimer(at: later))
        #expect(restored.showsPause(hovering: true))
        #expect(restored.showsHide(hovering: true))
    }

    @Test func captureWhilePresentingWithVisibleItemShowsNoBar() {
        let rig = NotchRig()
        rig.update { $0.hide = .hiddenWhilePresenting }
        rig.update { $0.state = .listening(.pushToTalk, sessionID: Self.session) }
        #expect(rig.bar.presentation == .presenting)
        #expect(!rig.canvas.isShown)
    }

    @Test(arguments: [NoticeQueue.KeepOnScreen.standard, .untilClosed])
    func hidingReplacesTheVisibleOutcomeWithAFiniteConfirmation(keep: NoticeQueue.KeepOnScreen) async throws {
        let clock = TestClock()
        let fixture = BarFixture(noticeClock: clock)
        defer { fixture.stop() }
        fixture.selectSurface(.island)
        var snapshot = fixture.host.snapshot
        snapshot.settings.keepNotices = keep
        fixture.host.update(snapshot)
        let outcome = NoticeCatalog.d1(app: "Synthetic editor")
        fixture.host.post(outcome)
        let outgoing = try #require(fixture.notices.queue.visible)
        #expect(outgoing.notice == outcome)
        try #require(await eventually { fixture.canvas.acceptsBodyClicks })

        snapshot.hide = keep == .standard ? .hiddenForOneHour : .hiddenUntilNextLaunch
        fixture.host.update(snapshot)
        let confirmation = try #require(fixture.notices.queue.visible)
        #expect(confirmation.notice.row == .c1 && confirmation.surface == .notch)
        #expect(confirmation.deadline == 6)
        #expect(fixture.notices.queue.conditions.hidden)
        #expect(fixture.canvas.isShown && !fixture.canvas.sensorActive && !fixture.canvas.acceptsBodyClicks)
        fixture.host.perform(.notice(outcome, presentationID: outgoing.presentationID))
        #expect(fixture.notices.queue.visible == confirmation)
        fixture.host.post(NoticeCatalog.d6())
        #expect(fixture.notices.queue.visible == confirmation)

        try #require(await eventually { clock.sleepers == 1 })
        clock.advance(by: .seconds(6))
        try #require(await eventually { fixture.notices.queue.visible == nil })
        try #require(await eventually { !fixture.canvas.isShown })
        #expect(!fixture.canvas.sensorActive && !fixture.canvas.acceptsBodyClicks)
        #expect(fixture.canvas.ignoresMouseEvents && fixture.pointer.installed == 0)
        fixture.host.post(NoticeCatalog.b2(device: "Synthetic input"))
        #expect(fixture.notices.queue.visible?.notice.row == .b2)
        #expect(fixture.canvas.isShown && !fixture.canvas.sensorActive)
    }

    @Test(arguments: [false, true]) func lockOverridesBothBarModes(presentingFallback: Bool) {
        let rig = NotchRig()
        let workspace = NotificationCenter()
        let session = NotificationCenter()
        let availability = IslandScreenAvailability(workspace: workspace, session: session) {
            rig.host.setScreenSuppressed($0)
        }
        rig.host.setStatusItemHidden(presentingFallback)
        rig.update {
            $0.surface = presentingFallback ? .island : .floatingBar
            $0.hide = presentingFallback ? .hiddenWhilePresenting : .shown
            $0.state = .listening(.pushToTalk, sessionID: Self.session)
        }
        let activeBar = presentingFallback ? FloatingBarStateMap.Presentation.captureOnly : .shows
        #expect(rig.bar.presentation == activeBar)

        session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        #expect(rig.bar.presentation == .screenUnavailable)
        #expect(!rig.canvas.isShown && !rig.canvas.sensorActive)
        #expect(rig.host.queue.conditions.locked)

        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(rig.bar.presentation == .screenUnavailable)
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        session.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(rig.bar.presentation == .screenUnavailable)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(rig.bar.presentation == activeBar)
        #expect(!rig.host.queue.conditions.locked)
        #expect(!availability.suppressed)
    }

    /// An unlock or a wake that never arrived must not hide the next dictation; a screen that is locked still does.
    @Test(arguments: [false, true]) func theDictationKeyClearsAGateWhoseEndWasMissed(stillLocked: Bool) {
        let rig = NotchRig()
        let workspace = NotificationCenter()
        let session = NotificationCenter()
        let availability = IslandScreenAvailability(
            workspace: workspace, session: session,
            live: .init(locked: { stillLocked }, displayAsleep: { false })
        ) { rig.host.setScreenSuppressed($0) }
        rig.update { $0.surface = .island }
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        #expect(availability.suppressed)

        availability.recheck()
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes", surface: .island)
        #expect(availability.suppressed == stillLocked)
        #expect(rig.canvas.isShown == !stillLocked)
    }

    /// The whole path: a wake that never arrived, then a real start of dictation through the live link.
    @Test func aDictationShowsAfterAWakeThatNeverArrived() async throws {
        let fixture = BarFixture()
        let workspace = NotificationCenter()
        let link = fixture.liveLink(
            workspace: workspace, screen: .init(locked: { false }, displayAsleep: { false }), read: { .normalWindow })
        defer { link.host.setScreenSuppressed(true) }
        link.start()
        fixture.bar.start()
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(link.host.snapshot.locked)

        fixture.dictation.startFromMenu()
        defer { fixture.dictation.stop() }
        #expect(!link.host.snapshot.locked)
        #expect(await eventually { fixture.hasVisibleBar })
    }

    @Test func aSleepingDisplayKeepsTheNotchSuppressed() {
        let workspace = NotificationCenter()
        let availability = IslandScreenAvailability(
            workspace: workspace, session: NotificationCenter(),
            live: .init(locked: { false }, displayAsleep: { true })
        ) { _ in }
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        availability.recheck()
        #expect(availability.suppressed)
    }

    /// AppKit suspends distributed delivery while Halo is inactive; the lock gate must still open at once.
    @Test func anUnlockArrivesWhileDistributedDeliveryIsSuspended() async throws {
        let center = DistributedNotificationCenter.default()
        let wasSuspended = center.suspended
        center.suspended = true
        defer { center.suspended = wasSuspended }
        let names = (
            locked: Notification.Name("halo.test.locked.\(UUID())"),
            unlocked: Notification.Name("halo.test.unlocked.\(UUID())")
        )
        let availability = IslandScreenAvailability(
            workspace: NotificationCenter(), session: center, lockNames: names
        ) { _ in }
        // The control, before anything immediate, which would release it: an ordinary observer hears nothing yet.
        let ordinary = Notification.Name("halo.test.ordinary.\(UUID())")
        var held = 0
        let control = center.addObserver(forName: ordinary, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { held += 1 }
        }
        defer { center.removeObserver(control) }
        func post(_ name: Notification.Name) { center.postNotificationName(name, object: nil, userInfo: nil) }
        post(ordinary)
        try await Task.sleep(for: .milliseconds(300))
        #expect(held == 0)
        post(names.locked)
        try await poll { availability.suppressed }
        post(names.unlocked)
        try await poll { !availability.suppressed }
    }

    private func poll(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timingBudget(.seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(condition())
    }

    @Test func sleepOrdersOutTheNotchWithoutReplayingItsNotice() {
        let rig = NotchRig()
        let workspace = NotificationCenter()
        let availability = IslandScreenAvailability(workspace: workspace, session: NotificationCenter()) {
            rig.host.setScreenSuppressed($0)
        }
        rig.host.post(NoticeCatalog.d1(app: "Notes"))
        #expect(rig.canvas.isShown && rig.pointer.installed == 1)
        let commits = rig.canvas.commits.count

        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(availability.suppressed)
        #expect(rig.canvas.commits.count == commits)
        #expect(!rig.canvas.isShown && !rig.canvas.sensorActive)
        #expect(rig.canvas.ignoresMouseEvents && !rig.canvas.acceptsBodyClicks)
        #expect(rig.pointer.installed == 0)
        rig.host.post(NoticeCatalog.d8())
        #expect(rig.host.queue.visible == nil)

        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(rig.host.queue.visible?.notice.row == .d8)
        rig.notices.close()
        #expect(rig.host.queue.visible == nil)
    }

    @Test func environmentRules() {
        var env = NotchEnvironment(
            surface: .island, hide: .shown, locked: false, statusItemHidden: false, capturing: false)
        #expect(env.notchDraws && env.sensorOn && env.bar == .yieldsToIsland)
        env.locked = true
        #expect(!env.notchDraws)
        env.locked = false
        env.surface = .floatingBar
        #expect(!env.notchDraws && env.bar == .shows)
        env.hide = .hiddenUntilNextLaunch
        #expect(env.bar == .hidden(captureIndicator: false))
        env.statusItemHidden = true
        env.capturing = true
        #expect(env.bar == .hidden(captureIndicator: true))
    }
}
