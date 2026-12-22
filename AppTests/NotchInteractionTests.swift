import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The dial's controls, More and Microphone (improve-notch-island D12, tasks 10.1, 10.3 and 10.4), over recording
/// actions, suite-named settings and a renderer over fakes. Nothing here pops a menu up or activates Halo.
@MainActor @Suite struct NotchInteractionTests {
    private static func transcript(raw: String = "um send it", text: String = "Send it.") -> LastTranscript {
        LastTranscript(text: text, rawText: raw, language: .en, time: Date(), cancelled: false, sessionID: UUID())
    }

    // MARK: Controls (task 10.1)

    @Test func everyControlRunsTheStatusItemsAction() {
        let rig = NotchToolsRig()
        rig.last = Self.transcript()
        let actions: [DialAction] = [
            .startDictation, .insertNow, .togglePause, .cancelDictation, .cancelKeepingWords, .pasteLast, .copyLast,
            .pasteLastAsSpoken, .copyLastAsSpoken,
        ]
        for action in actions { rig.tools.perform(action) }
        #expect(
            rig.calls == [
                "start", "insertNow", "togglePause", "cancelDictation", "cancelDictation", "pasteLast", "copyLast",
                "pasteLastAsSpoken", "copyLastAsSpoken",
            ])
        rig.tools.perform(.openDictations)
        #expect(rig.calls.last == "openDictations \(DictationHistory.key(rig.last!.sessionID!))")
        // The meeting's controls (add-notch-meetings D8, D9), each once.
        rig.calls.removeAll()
        let meetingActions: [DialAction] = [
            .startMeeting, .stopMeeting, .recordOffer(pid: 900, appName: "Zoom"), .pauseMeeting, .resumeMeeting,
            .openMeeting,
        ]
        for action in meetingActions { #expect(rig.tools.perform(action)) }
        #expect(
            rig.calls == [
                "startMeeting", "stopMeeting", "recordOfferedCall 900 Zoom", "pauseMeeting", "resumeMeeting",
                "openMeeting",
            ])
    }

    /// Paste as Spoken is the Option-click of Paste, Copy as Spoken of Copy (add-notch-meetings D9). The view sends
    /// `slot.action(option:)` with the session the dial shows, as a click does.
    @Test func optionClickOnPasteAndCopyUsesTheWordsAsSpoken() throws {
        var performed: [DialAction] = []
        let rig = NotchToolsRig(
            rig: NotchRig(perform: {
                performed.append($0)
                return true
            }))
        let last = Self.transcript()
        rig.last = last
        rig.sync()
        let dial = try #require(rig.openDial())
        let paste = try #require(dial.slots[1])
        let copy = try #require(dial.slots[2])
        #expect(paste.caption.hasSuffix("Option: as spoken"))
        let actions = try #require(rig.rig.canvas.actions)
        let session = try #require(dial.transcriptSession)
        actions.performTranscript(paste.action(option: true), session)
        actions.performTranscript(copy.action(option: true), session)
        actions.performTranscript(paste.action(option: false), session)
        #expect(performed == [.pasteLastAsSpoken, .copyLastAsSpoken, .pasteLast])

        // Without a cleanup edit there is nothing different to paste: Option-click is a plain Paste.
        performed.removeAll()
        rig.last = Self.transcript(raw: "Send it.", text: "Send it.")
        rig.sync()
        let plain = try #require(rig.dial?.slots[1])
        #expect(plain.alternate == nil)
        actions.performTranscript(plain.action(option: true), try #require(rig.dial?.transcriptSession))
        #expect(performed == [.pasteLast])
    }

    @Test func copyShowsTheCheckmarkForTwoSecondsFromTheLatestWrite() async throws {
        let clock = TestClock()
        let rig = NotchToolsRig(rig: NotchRig(copyClock: clock, perform: { $0 == .copyLast }))
        rig.last = Self.transcript()
        rig.sync()
        let copy = try #require(rig.openDial()?.slots[2])
        #expect(copy.symbol == "doc.on.doc")
        // The renderer holds the checkmark after the injected write succeeds.
        rig.rig.host.perform(copy.action)
        #expect(rig.dial?.slots[2]?.symbol == "checkmark")
        #expect(rig.dial?.slots[2]?.label == "Copied")
        try #require(await eventually { clock.sleepers == 1 })
        clock.advance(by: .milliseconds(999))
        rig.rig.host.perform(copy.action)
        try #require(await eventually { clock.sleepers == 1 })
        clock.advance(by: .milliseconds(1_999))
        #expect(clock.sleepers == 1)
        #expect(rig.dial?.slots[2]?.symbol == "checkmark")
        clock.advance(by: .milliseconds(1))
        #expect(await eventually { rig.dial?.slots[2]?.symbol == "doc.on.doc" })

        // Time spent waiting for the MainActor still counts from the accepted write.
        rig.rig.host.perform(copy.action)
        clock.advance(by: .seconds(2))
        #expect(await eventually { rig.dial?.slots[2]?.symbol == "doc.on.doc" })
    }

    @Test func copyAsSpokenUsesTheSameCopiedConfirmation() throws {
        let rig = NotchToolsRig(rig: NotchRig(perform: { $0 == .copyLastAsSpoken }))
        rig.last = Self.transcript()
        rig.sync()
        _ = try #require(rig.openDial()?.slots[2])
        rig.rig.host.perform(.copyLastAsSpoken)
        #expect(rig.dial?.slots[2]?.symbol == "checkmark")
        #expect(rig.dial?.slots[2]?.label == "Copied")
    }

    @Test func shelfCopyReadsCopiedUntilTheSetClears() throws {
        let tools = NotchToolsRig()
        tools.rig.update {
            $0.settings.showRecentDictations = true
            $0.historyOn = true
        }
        tools.rig.host.setShelf([
            NotchShelfRow(
                id: "earlier", time: "13:41", app: "Slack", duration: 4, preview: "See you at three.",
                outcome: .inserted)
        ])
        tools.rig.host.showControls()
        tools.rig.host.showControls()
        tools.rig.host.setShelfCopied(["earlier"])
        let confirmed = try #require(tools.dial?.shelf.first { $0.id == "earlier" })
        #expect(confirmed.copyConfirmed && confirmed.showsCopy)
        #expect(confirmed.accessibilityActions == ["Copy"])
        tools.rig.host.setShelfCopied([])
        let cleared = try #require(tools.dial?.shelf.first { $0.id == "earlier" })
        #expect(!cleared.copyConfirmed && !cleared.showsCopy)
    }

    @Test func aNewTranscriptDoesNotInheritTheCopyCheckmark() throws {
        let rig = NotchToolsRig(rig: NotchRig(perform: { $0 == .copyLast }))
        rig.last = Self.transcript()
        rig.sync()
        let copy = try #require(rig.openDial()?.slots[2])
        rig.rig.host.perform(copy.action)
        try #require(rig.dial?.slots[2]?.symbol == "checkmark")

        rig.last = Self.transcript(raw: "the next message", text: "The next message.")
        rig.sync()
        #expect(rig.dial?.slots[2]?.symbol == "doc.on.doc")
    }

    @Test(arguments: [false, true])
    func closingTheCopyConfirmationReturnsToSensorOnlyRest(expired: Bool) async throws {
        let clock = TestClock()
        let mounted = NotchRig(copyClock: clock, perform: { $0 == .copyLast })
        let rig = NotchToolsRig(rig: mounted)
        rig.last = Self.transcript()
        rig.sync()
        mounted.host.showControls()
        let copy = try #require(rig.dial?.slots[2])
        mounted.host.perform(copy.action)
        try #require(await eventually { clock.sleepers == 1 })

        mounted.host.dialKey(.close)
        #if DEBUG
            #expect(mounted.host.restCost.scheduledTimers == 1)
        #endif
        try #require(await eventually { mounted.canvas.sensorActive && !mounted.canvas.isShown })
        #expect(clock.sleepers == 0)
        #if DEBUG
            #expect(mounted.host.restCost.scheduledTimers == 0)
        #endif

        clock.advance(by: expired ? .seconds(2) : .seconds(1))
        mounted.host.showControls()
        #expect(rig.dial?.slots[2]?.symbol == (expired ? "doc.on.doc" : "checkmark"))
        if !expired {
            try #require(await eventually { clock.sleepers == 1 })
            clock.advance(by: .seconds(1))
            #expect(await eventually { rig.dial?.slots[2]?.symbol == "doc.on.doc" })
        }
    }

    @Test func copyCheckmarkRedrawsWhenItsDeadlinePassesDuringCommit() async throws {
        let clock = TestClock()
        let canvasRig = NotchRig(copyClock: clock, perform: { $0 == .copyLast })
        let rig = NotchToolsRig(rig: canvasRig)
        rig.last = Self.transcript()
        rig.sync()
        canvasRig.host.showControls()
        let copy = try #require(rig.dial?.slots[2])
        var paintedCheckmark = false
        canvasRig.canvas.afterCommit = {
            guard rig.dial?.slots[2]?.symbol == "checkmark" else { return }
            canvasRig.canvas.afterCommit = nil
            paintedCheckmark = true
            clock.advance(by: .seconds(2))
        }
        defer { canvasRig.canvas.afterCommit = nil }

        canvasRig.host.perform(copy.action)
        try #require(paintedCheckmark)
        #expect(await eventually { rig.dial?.slots[2]?.symbol == "doc.on.doc" })
    }

    // MARK: The status figure (task 10.6)

    @Test func theRenderedFigurePrefersAttentionThenUnseenDictationOverDownload() async throws {
        let download = StatusFigure.download(modelName: "Parakeet Ultra", percent: 62)
        let tools = NotchToolsRig(rig: NotchRig(download: { NotchDownload(figure: download) }, clock: { 10 }))
        let rig = tools.rig
        let dictation = NoticeCatalog.d1(app: "Figma")
        let attention = NoticeCatalog.h3()

        rig.update { $0.settings.attentionNotices = false }
        rig.host.post(dictation)
        rig.notices.hotkeyDown()
        rig.update { _ in }
        rig.host.post(attention)

        let attentionFigure = try #require(tools.openDial()?.statusFigure)
        #expect(attentionFigure == .notice(attention))
        let actions = try #require(rig.canvas.actions)
        rig.pointer.send(.leftDown, to: rig.global(x: 400, y: 400))
        try #require(tools.dial == nil)
        try await waitUntil(timeout: waitLimit(.seconds(2))) { !rig.canvas.isShown }
        actions.perform(attentionFigure.action)
        try #require(rig.host.queue.visible == nil, "a retained button cannot open a notice after the dial closes")

        let currentAttentionFigure = try #require(tools.openDial()?.statusFigure)
        actions.perform(currentAttentionFigure.action)
        #expect(rig.canvas.commits.last?.content.body == .notice(attention))
        rig.notices.close()
        rig.notices.resolve(key: attention.key)

        let dictationFigure = try #require((tools.dial ?? tools.openDial())?.statusFigure)
        #expect(dictationFigure == .notice(dictation))
        actions.perform(attentionFigure.action)
        #expect(rig.host.queue.visible == nil)
        actions.perform(dictationFigure.action)
        #expect(rig.canvas.commits.last?.content.body == .notice(dictation))
    }

    @Test(arguments: [CGPoint(x: 14, y: 0), CGPoint(x: 23, y: 0), CGPoint(x: 14, y: 9)])
    func onlyTheNoticeGlyphKeepsTheBandClickForTheButton(offset: CGPoint) throws {
        let tools = NotchToolsRig(rig: NotchRig(clock: { 10 }))
        let rig = tools.rig
        let notice = NoticeCatalog.h3()
        rig.update { $0.settings.attentionNotices = false }
        rig.host.post(notice)
        let figure = try #require(tools.openDial()?.statusFigure)
        #expect(figure == .notice(notice))

        // The 16 pt glyph starts 6 pt from the housing and is centered vertically in the wing.
        let point = rig.global(x: rig.metrics.n / 2 + offset.x, y: rig.metrics.h / 2 + offset.y)
        try #require(rig.host.hitTester?.contains(point) == true)
        rig.pointer.send(.leftDown, to: point)
        if offset == CGPoint(x: 14, y: 0) {
            try #require(tools.dial != nil, "mouse down on the glyph must leave the button available")
            // The SwiftUI button dispatches on mouse up, not from the monitor.
            let actions = try #require(rig.canvas.actions)
            actions.perform(figure.action)
            #expect(rig.canvas.commits.last?.content.body == .notice(notice))
        } else {
            #expect(tools.dial == nil, "clicks just outside the glyph must dismiss the dial")
            #expect(rig.host.queue.visible == nil)
        }
    }

    @Test(arguments: [true, false])
    func theDownloadPercentageOpensB4OnlyInsideItsButton(onFigure: Bool) throws {
        final class Calls { var modelEffects: [String] = [] }
        let calls = Calls()
        var effects = NoticeCenter.Effects()
        effects.openModels = { calls.modelEffects.append("openModels") }
        effects.downloadModel = { _ in calls.modelEffects.append("downloadModel") }
        let progress = StatusFigure.download(modelName: "Parakeet Ultra", percent: 62)
        let tools = NotchToolsRig(
            rig: NotchRig(effects: effects, download: { NotchDownload(figure: progress) }, clock: { 10 }))
        let rig = tools.rig
        let figure = try #require(tools.openDial()?.statusFigure)
        #expect(figure == progress)
        #expect(figure.figure == "62%")

        let content = try #require(rig.canvas.commits.last?.content)
        let frame = try #require(content.statusFigureButtonFrame, "the percentage must have a button in the band")
        let point = rig.global(x: onFigure ? frame.midX : frame.maxX + 1, y: frame.midY)
        try #require(rig.host.hitTester?.contains(point) == true)
        rig.pointer.send(.leftDown, to: point)
        if onFigure {
            try #require(tools.dial != nil, "mouse down on the percentage must leave the button available")
            let notice = NoticeCatalog.b4(modelName: "Parakeet Ultra", percent: 62)
            let actions = try #require(rig.canvas.actions)
            actions.perform(figure.action)
            #expect(rig.canvas.commits.last?.content.body == .notice(notice))
            #expect(rig.host.queue.visible?.notice == notice)
        } else {
            #expect(tools.dial == nil, "clicking just outside the percentage must dismiss the dial")
            #expect(rig.host.queue.visible == nil)
        }
        #expect(calls.modelEffects.isEmpty, "showing B4 must not open Settings or install a model")
    }

    @Test func redrawsDoNotResampleAnEmptyDownloadFigure() throws {
        final class Reads { var count = 0 }
        let reads = Reads()
        let tools = NotchToolsRig(
            rig: NotchRig(download: {
                reads.count += 1
                return NotchDownload()
            }))
        #expect(reads.count == 0)
        #expect(try #require(tools.openDial()).statusFigure == nil)
        #expect(reads.count == 1)
        tools.rig.update { $0.increaseContrast = true }
        tools.rig.update { $0.increaseContrast = false }
        #expect(reads.count == 1, "redraws must reuse the empty sample too")
    }

    @Test func aSpeechDownloadCanStartAndFinishWithTheDialOpen() async throws {
        final class Source {
            var count = 0
            var readiness: [ModelSpec.ID: ModelReadiness] = [:]
        }
        let source = Source()
        let tools = NotchToolsRig(
            rig: NotchRig(download: {
                source.count += 1
                return NotchDownload.sample(source.readiness, language: .en)
            }))
        let rig = tools.rig
        rig.update { $0.speech = .notReady }
        #expect(try #require(tools.openDial()).slots[0]?.label == "Start dictation: speech model isn't ready")
        let progress = StatusFigure.download(modelName: "Parakeet TDT v2", percent: 62)
        let v2 = ModelRegistry.parakeetV2.id
        source.readiness[v2] = .downloading(completedBytes: 62, totalBytes: 100)
        source.readiness[ModelRegistry.s1MiniQ4KM.id] = .downloading(completedBytes: 10, totalBytes: 100)
        rig.host.downloadAvailabilityChanged()
        rig.update { $0.increaseContrast = true }
        #expect(source.count == 1)
        try await waitUntil(timeout: waitLimit(.seconds(3))) { tools.dial?.statusFigure == progress }
        #expect(source.count == 2)
        #expect(tools.dial?.slots[0]?.label == "Start dictation: model downloading")
        #expect(tools.dial?.slots[0]?.enabled == false)

        source.readiness[v2] = .ready(URL(fileURLWithPath: "/fixture/parakeet-v2"))
        source.readiness[ModelRegistry.s1MiniQ4KM.id] = nil
        rig.host.downloadAvailabilityChanged()
        rig.update { $0.speech = .ready }
        #expect(tools.dial?.slots[0]?.enabled == true)
        #expect(source.count == 2)
        try await waitUntil(timeout: waitLimit(.seconds(3))) { tools.dial?.statusFigure == nil }
        #expect(source.count == 3)

        rig.host.pointer(.leftDown, NotchPointer(location: rig.global(x: 400, y: 400), buttons: 1))
        #expect(tools.dial == nil)
        source.readiness[v2] = .downloading(completedBytes: 0, totalBytes: 100)
        rig.host.downloadAvailabilityChanged()
        #expect(source.count == 3)
    }

    @Test func cleanupAndUnsupportedSpeechDownloadsDoNotDisableStartAsDownloading() {
        let transfer = ModelReadiness.downloading(completedBytes: 0, totalBytes: 100)
        let cleanup = NotchDownload.sample([ModelRegistry.s1MiniQ4KM.id: transfer], language: .en)
        #expect(cleanup.figure == .download(modelName: ModelRegistry.s1MiniQ4KM.displayName, percent: 0))
        #expect(!cleanup.speechIsDownloading)
        let v2 = NotchDownload.sample([ModelRegistry.parakeetV2.id: transfer], language: .de)
        #expect(!v2.speechIsDownloading)
    }

    @Test func theDownloadFigureIsReadOnceASecondOnlyWhileOpen() async throws {
        final class Reads { var count = 0 }
        let reads = Reads()
        let rig = NotchToolsRig(
            rig: NotchRig(download: {
                reads.count += 1
                return NotchDownload(figure: .download(modelName: "Parakeet Ultra", percent: 40 + reads.count))
            }))
        #expect(reads.count == 0)
        let dial = try #require(rig.openDial())
        #expect(dial.statusFigure == .download(modelName: "Parakeet Ultra", percent: 41))
        #expect(reads.count == 1)
        try await waitUntil(timeout: waitLimit(.seconds(2))) { reads.count >= 2 }
        #expect(rig.dial?.statusFigure == .download(modelName: "Parakeet Ultra", percent: 40 + reads.count))
        // Closed: the reading stops.
        rig.rig.host.pointer(.leftDown, NotchPointer(location: rig.rig.global(x: 400, y: 400), buttons: 1))
        rig.rig.pointer.location = rig.rig.global(x: 400, y: 400)
        let settled = reads.count
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(reads.count == settled)
    }

    @Test func lateDownloadWakeRefreshesOnceAndKeepsTheActualReadCadence() async throws {
        let clock = TestClock()
        var reads = 0
        let mounted = NotchRig(
            download: {
                reads += 1
                return NotchDownload(figure: .download(modelName: "Parakeet Ultra", percent: 40 + reads))
            }, clock: { clock.now.offset / .seconds(1) }, dialWakeClock: clock)
        let tools = NotchToolsRig(rig: mounted)
        defer { mounted.host.setScreenSuppressed(true) }
        try #require(tools.openDial()?.statusFigure == .download(modelName: "Parakeet Ultra", percent: 41))
        #expect(reads == 1)

        clock.advance(by: .milliseconds(2_500))
        try #require(await eventually { reads == 2 && clock.sleepers == 1 })
        #expect(tools.dial?.statusFigure == .download(modelName: "Parakeet Ultra", percent: 42))
        clock.advance(by: .milliseconds(999))
        #expect(reads == 2 && clock.sleepers == 1)
        clock.advance(by: .milliseconds(1))
        try #require(await eventually { reads == 3 && clock.sleepers == 1 })

        let away = mounted.global(x: 400, y: 400)
        mounted.pointer.location = away
        mounted.host.pointer(.leftDown, NotchPointer(location: away, buttons: 1))
        #expect(tools.dial == nil)
        #expect(clock.sleepers == 0)
        mounted.host.downloadAvailabilityChanged()
        clock.advance(by: .seconds(5))
        await Task.yield()
        #expect(clock.sleepers == 0 && reads == 3)
    }

    // MARK: More (task 10.3)

    @Test func choosingALanguageWritesTheDictationLanguage() {
        let rig = NotchToolsRig()
        let menu = rig.tools.moreMenu()
        #expect(menu.item(withTitle: "Language")?.submenu?.item(withTitle: "English")?.state == .on)
        rig.choose("German", in: menu, path: ["Language"])
        #expect(rig.settings.language == .de)
        #expect(rig.defaults.string(forKey: DictationSettings.Key.language) == "de")
        #expect(rig.tools.moreMenu().item(withTitle: "Language")?.submenu?.item(withTitle: "German")?.state == .on)
    }

    @Test func cleanUpDictationTogglesTheCleanupSetting() {
        let rig = NotchToolsRig()
        #expect(rig.tools.moreMenu().item(withTitle: NotchTools.cleanUpTitle)?.state == .on)
        rig.choose(NotchTools.cleanUpTitle, in: rig.tools.moreMenu())
        #expect(rig.cleanup.enabled == false)
        #expect(rig.defaults.object(forKey: CleanupSettings.Key.enabled) as? Bool == false)
        #expect(rig.tools.moreMenu().item(withTitle: NotchTools.cleanUpTitle)?.state == .off)
    }

    @Test func listeningModeAndShowHaloInWriteTheirSettings() {
        let rig = NotchToolsRig()
        rig.choose("Tap to start, tap again to stop", in: rig.tools.moreMenu(), path: ["Listening Mode"])
        #expect(rig.settings.keyBehavior == .tap)
        #expect(rig.defaults.string(forKey: DictationSettings.Key.keyBehavior) == "tap")
        rig.choose("Floating bar", in: rig.tools.moreMenu(), path: ["Show Halo In"])
        #expect(rig.settings.showHaloIn == "floatingBar")
        #expect(rig.defaults.string(forKey: DictationSettings.Key.showHaloIn) == "floatingBar")
        rig.choose(NotchTools.showLastTitle, in: rig.tools.moreMenu())
        #expect(rig.settings.showLastDictation == false)
        rig.choose(NotchTools.showRecentTitle, in: rig.tools.moreMenu())
        #expect(rig.settings.showRecentDictations)
        #expect(rig.defaults.object(forKey: DictationSettings.Key.showRecentDictations) as? Bool == true)
    }

    @Test func hideWhilePresentingAndHideHaloSetTheHideState() {
        let rig = NotchToolsRig()
        rig.choose(NotchTools.presentingTitle, in: rig.tools.moreMenu())
        #expect(rig.hide == .hiddenWhilePresenting)
        #expect(rig.tools.moreMenu().item(withTitle: NotchTools.presentingTitle)?.state == .on)
        rig.choose(NotchTools.presentingTitle, in: rig.tools.moreMenu())
        #expect(rig.hide == .shown)
        rig.choose("For 1 Hour", in: rig.tools.moreMenu(), path: ["Hide Halo"])
        #expect(rig.hide == .hiddenForOneHour)
        rig.choose("Until Halo Relaunches", in: rig.tools.moreMenu(), path: ["Hide Halo"])
        #expect(rig.hide == .hiddenUntilNextLaunch)
    }

    @Test func undoAIEditAppearsOnlyWithHistoryOnAndChangedWords() {
        let rig = NotchToolsRig()
        rig.last = Self.transcript()
        rig.sync()
        #expect(rig.tools.moreMenu().item(withTitle: "Undo AI Edit") != nil)
        #expect(rig.tools.moreMenu().item(withTitle: "Paste Last Transcript as Spoken") != nil)
        rig.historyOn = false
        rig.sync()
        #expect(rig.tools.moreMenu().item(withTitle: "Undo AI Edit") == nil)
        // Paste as Spoken reads memory only, so it stays with history off.
        #expect(rig.tools.moreMenu().item(withTitle: "Paste Last Transcript as Spoken") != nil)
        rig.historyOn = true
        rig.last = Self.transcript(raw: "Send it.", text: "Send it.")
        rig.sync()
        #expect(rig.tools.moreMenu().item(withTitle: "Undo AI Edit") == nil)
        #expect(rig.tools.moreMenu().item(withTitle: "Paste Last Transcript as Spoken") == nil)
        // A password field's words offer nothing.
        rig.last = Self.transcript()
        rig.sync()
        rig.rig.update { $0.lastTranscriptDisposition = .passwordField }
        #expect(rig.tools.moreMenu().item(withTitle: "Undo AI Edit") == nil)
        #expect(rig.tools.moreMenu().item(withTitle: "Paste Last Transcript as Spoken") == nil)
    }

    @Test func showRecentIsDisabledWithHistoryOff() {
        let rig = NotchToolsRig()
        rig.historyOn = false
        let item = rig.tools.moreMenu().item(withTitle: NotchTools.showRecentTitle)
        #expect(item?.isEnabled == false)
        #expect(item?.toolTip == "Turn on Keep dictations in Privacy")
    }

    @Test func aControlClickIsASecondaryClick() {
        #expect(NotchHitTester.Event.Kind(.leftMouseDown, control: true) == .rightDown)
        #expect(NotchHitTester.Event.Kind(.leftMouseDown) == .leftDown)
        #expect(NotchHitTester.Event.Kind(.rightMouseDown) == .rightDown)
    }

    @Test func moreCarriesTheStatusMenuOnlyWhileTheStatusItemIsHidden() {
        let rig = NotchToolsRig()
        let status = NSMenu()
        status.addItem(NSMenuItem(title: "Open Halo", action: nil, keyEquivalent: ""))
        status.addItem(NSMenuItem(title: "Diagnostics…", action: nil, keyEquivalent: ""))
        status.addItem(NSMenuItem(title: "Quit Halo", action: nil, keyEquivalent: "q"))
        rig.statusMenu = status
        #expect(rig.tools.moreMenu().item(withTitle: "Quit Halo") == nil)
        rig.statusItemHidden = true
        let menu = rig.tools.moreMenu()
        #expect(menu.item(withTitle: "Quit Halo") != nil)
        #expect(menu.item(withTitle: "Diagnostics…") != nil)
        #expect(menu.items.filter { $0.title == "Open Halo" }.count == 1)
    }

    @Test func moreAndMicrophonePopUpUnderTheirSlots() throws {
        let rig = NotchToolsRig()
        _ = try #require(rig.openDial())
        rig.tools.perform(.showMore)
        rig.tools.perform(.chooseMicrophone)
        #expect(rig.popUps.map { $0.menu.title } == ["More", "Microphone"])
        let more = try #require(rig.rig.host.anchor(of: .more))
        let microphone = try #require(rig.rig.host.anchor(of: .microphone))
        #expect(rig.popUps[0].at == more)
        #expect(rig.popUps[1].at == microphone)
        // Both sit under the controls row, inside the dial's column, and More is right of Microphone.
        #expect(more.y < rig.rig.metrics.top - rig.rig.metrics.t)
        #expect(more.x > microphone.x)
        #expect(abs(more.x - rig.rig.metrics.cx) < NotchLayout.contentWidth / 2)
    }

    // MARK: Show Halo Controls (task 11.2)

    /// The committed shape.
    private static func shape(_ rig: NotchRig) -> NotchShapeState? {
        rig.canvas.commits.last?.content.shape
    }

    private static func isDial(_ shape: NotchShapeState?) -> Bool {
        if case .dial? = shape { true } else { false }
    }

    @Test func theShortcutOpensTheDialPinned() {
        let rig = NotchRig()
        rig.host.showControls()
        #expect(Self.isDial(Self.shape(rig)))
        #expect(rig.host.pinned)
        // The focus ring starts on the first enabled slot.
        #expect(rig.canvas.commits.last?.content.focus == .slot(0))
    }

    @Test func aSecondPressOpensTheHubWithTheShelfOnAndClosesWithoutIt() {
        // Shelf on, with a row before the last dictation: dial, hub, closed.
        let rig = NotchRig()
        rig.update {
            $0.settings.showRecentDictations = true
            $0.historyOn = true
        }
        rig.host.setShelf([
            NotchShelfRow(
                id: "earlier", time: "13:41", app: "Slack", duration: 4, preview: "See you at three.",
                outcome: .inserted)
        ])
        rig.host.showControls()
        #expect(Self.isDial(Self.shape(rig)))
        rig.host.showControls()
        guard case .hub? = Self.shape(rig) else {
            Issue.record("the second press did not open the hub")
            return
        }
        #expect(rig.host.pinned)
        rig.host.showControls()
        #expect(rig.host.committed == nil)
        #expect(!rig.canvas.acceptsBodyClicks)
        #expect(!rig.host.pinned)

        // Shelf off: the second press closes.
        let off = NotchRig()
        off.host.showControls()
        #expect(off.host.pinned)
        off.host.showControls()
        #expect(off.host.committed == nil)
        #expect(!off.canvas.acceptsBodyClicks)
        #expect(!off.host.pinned)
    }

    @Test func turningOffLastWordsAndRecentUpdatesAnOpenShelfDuringCapture() throws {
        let rig = NotchRig()
        let state = HaloPlatform.DictationState.listening(.toggle, sessionID: UUID())
        let last = Self.transcript()
        var gate = IslandSettingsApply(live: IslandSettings(showRecentDictations: true))
        gate.capturing = true
        rig.update {
            $0.state = state
            $0.settings = gate.live
            $0.lastTranscript = last
            $0.historyOn = true
        }
        rig.host.setShelf([Self.shelfRow])
        rig.host.showControls()
        rig.host.showControls()
        let open = try #require(Self.renderedDial(rig))
        #expect(open.text == last.text)
        #expect(open.shelf.first?.text == Self.shelfRow.preview)

        var edit = gate.live
        edit.showLastDictation = false
        gate.edit(edit)
        rig.update { $0.settings = gate.live }
        let hiddenWords = try #require(Self.renderedDial(rig))
        #expect(hiddenWords.text == nil)
        #expect(hiddenWords.shelf.first?.text == "Slack · 0:04")
        #expect(hiddenWords.shelf.first?.accessibilityLabel.contains(Self.shelfRow.preview) == false)
        #expect(rig.host.snapshot.state == state)

        edit.showRecentDictations = false
        gate.edit(edit)
        rig.update { $0.settings = gate.live }
        #expect(Self.shape(rig) == .capturingDial)
        #expect(Self.renderedDial(rig)?.shelf.isEmpty == true)
        #expect(rig.host.snapshot.state == state)
    }

    @Test func aShelfThatCannotFitRoutesToDictationsInstead() throws {
        var actions: [DialAction] = []
        let rig = NotchRig(perform: {
            actions.append($0)
            return true
        })
        let shallow = NotchMetrics(
            fixture: .init(size: CGSize(width: 1728, height: 700), leftAuxWidth: 771, rightAuxWidth: 772, h: 32, m: 34))
        rig.update {
            $0.metrics = shallow
            $0.settings.showRecentDictations = true
            $0.historyOn = true
        }
        rig.host.setShelf([Self.shelfRow])
        rig.host.showControls()
        let slot = try #require(Self.renderedDial(rig)?.slots[4])
        #expect(slot.id == .dictations)
        rig.host.perform(slot.action)
        #expect(actions == [.openDictations])
        #expect(Self.isDial(Self.shape(rig)))

        rig.host.showControls()
        #expect(rig.host.committed == nil)
    }

    @Test(arguments: ["setting", "history", "rows", "resize"])
    func anOpenShelfFallsBackToTheDialWhenItBecomesUnavailable(cause: String) throws {
        let rig = NotchRig()
        rig.update {
            $0.settings.showRecentDictations = true
            $0.historyOn = true
        }
        rig.host.setShelf([Self.shelfRow])
        rig.host.showControls()
        let recent = try #require(Self.renderedDial(rig)?.slots[4])
        try #require(recent.id == .recent)
        rig.host.perform(recent.action)
        #expect(Self.shape(rig) == .hub(rows: 1, withText: false))
        #expect(Self.renderedDial(rig)?.shelf.map(\.id) == [Self.shelfRow.id])
        rig.host.dialKey(.down)
        #expect(rig.canvas.commits.last?.content.focus == .shelfRow(0))

        switch cause {
        case "setting": rig.update { $0.settings.showRecentDictations = false }
        case "history": rig.update { $0.historyOn = false }
        case "rows": rig.host.setShelf([])
        default:
            rig.update {
                $0.metrics?.frame.size.height = 700
                $0.metrics?.visibleFrame.size.height = 666
            }
        }
        #expect(Self.shape(rig) == .dial(withText: false))
        #expect(Self.renderedDial(rig)?.slots[4]?.id == .dictations)
        #expect(Self.renderedDial(rig)?.shelf.isEmpty == true)
        #expect(rig.host.pinned)
        #expect(rig.canvas.commits.last?.content.focus == .slot(0))
        // A rendered Recent callback may arrive after the update; it must no longer reopen the hub.
        rig.host.perform(recent.action)
        #expect(Self.shape(rig) == .dial(withText: false))
    }

    private static var shelfRow: NotchShelfRow {
        NotchShelfRow(
            id: "earlier", time: "13:41", app: "Slack", duration: 4, preview: "Earlier words.", outcome: .inserted)
    }

    private static func renderedDial(_ rig: NotchRig) -> NotchContentState.Dial? {
        if case .dial(let dial)? = rig.canvas.commits.last?.content.body { dial } else { nil }
    }

    @Test func arrowsMoveTheFocusAndReturnRunsTheFocusedControl() {
        var actions: [DialAction] = []
        let mounted = NotchRig(perform: {
            actions.append($0)
            return $0 == .copyLast
        })
        let rig = NotchToolsRig(rig: mounted)
        rig.last = Self.transcript()
        rig.sync()
        rig.rig.host.showControls()
        rig.rig.host.dialKey(.right)
        rig.rig.host.dialKey(.right)
        #expect(rig.rig.canvas.commits.last?.content.focus == .slot(2))
        #expect(rig.dial?.slots[2]?.id == .copy)
        rig.rig.host.dialKey(.activate)
        // Copy ran: its slot shows the checkmark.
        #expect(actions == [.copyLast])
        #expect(rig.dial?.slots[2]?.symbol == "checkmark")
        #expect(rig.rig.host.pinned)
        // Esc closes.
        rig.rig.host.dialKey(.close)
        #expect(!rig.rig.host.pinned)
        #expect(rig.rig.host.committed == nil)
        #expect(!rig.rig.canvas.acceptsBodyClicks)
    }

    @Test func aPinnedDialStaysOpenAfterThePointerLeavesAndAnUnpinnedOneCloses() async throws {
        // Pinned: the pointer comes and goes, the dial stays.
        let pinned = NotchRig()
        pinned.host.showControls()
        let housing = pinned.global(x: 0, y: pinned.metrics.h / 2)
        pinned.pointer.location = housing
        pinned.host.pointer(.moved, NotchPointer(location: housing, buttons: 0))
        pinned.pointer.location = pinned.global(x: 400, y: 400)
        pinned.host.pointer(.moved, NotchPointer(location: pinned.pointer.location, buttons: 0))
        // Unpinned: opened by a click, closed after the 240 ms exit grace.
        let unpinned = NotchToolsRig()
        _ = unpinned.openDial()
        #expect(!unpinned.rig.host.pinned)
        let away = unpinned.rig.global(x: 400, y: 400)
        unpinned.rig.pointer.location = away
        unpinned.rig.host.pointer(.moved, NotchPointer(location: away, buttons: 0))
        #expect(unpinned.dial != nil, "closed before the exit grace")
        try await waitUntil(timeout: waitLimit(.seconds(2))) { unpinned.dial == nil }
        #expect(Self.isDial(Self.shape(pinned)))
        #expect(pinned.host.pinned)
    }

    enum HoverWakeTiming: CaseIterable {
        case onTime, lateTask, lateRender
    }

    @Test(arguments: HoverWakeTiming.allCases)
    func hoverWakeClosesAtTheOriginalPointerExitDeadline(timing: HoverWakeTiming) async throws {
        let clock = TestClock()
        let mounted = NotchRig(clock: { clock.now.offset / .seconds(1) }, dialWakeClock: clock)
        let tools = NotchToolsRig(rig: mounted)
        defer {
            mounted.canvas.afterCommit = nil
            mounted.host.setScreenSuppressed(true)
        }
        try #require(tools.openDial() != nil)
        if timing == .lateRender {
            let anchor = try #require(mounted.host.anchor(of: .start))
            let control = CGPoint(x: anchor.x + 16, y: anchor.y + 18)
            mounted.pointer.location = control
            mounted.host.pointer(.moved, NotchPointer(location: control, buttons: 0))
            try #require(mounted.host.committedContent?.hoveredControl == .start)
            mounted.canvas.afterCommit = {
                mounted.canvas.afterCommit = nil
                clock.advance(by: .milliseconds(500))
            }
        }
        let away = mounted.global(x: 400, y: 400)
        mounted.pointer.location = away
        mounted.host.pointer(.moved, NotchPointer(location: away, buttons: 0))
        switch timing {
        case .onTime:
            try #require(await eventually { clock.sleepers == 1 })
            clock.advance(by: .milliseconds(239))
            #expect(tools.dial != nil && clock.sleepers == 1)
            clock.advance(by: .milliseconds(2))
        case .lateTask:
            clock.advance(by: .milliseconds(500))
        case .lateRender:
            try #require(clock.now.offset == .milliseconds(500))
        }

        try #require(await eventually { tools.dial == nil })
        #expect(clock.sleepers == 0)
    }

    @Test func anotherAppBecomingFrontmostClosesAPinnedDial() {
        let rig = NotchRig()
        rig.host.showControls()
        #expect(rig.host.pinned)
        rig.host.frontmostChanged()
        #expect(!rig.host.pinned)
    }

    @Test func aBlockerReleasesPinnedKeysBeforeTheNoticeFrame() throws {
        let hotkeys = RecordingSessionKeys()
        let registrar = SessionKeyRegistrar(hotkeys, pauseChord: nil)
        let capturing = MachineSnapshot(active: ActiveSession(id: 1, mode: .toggle), keyHeld: false)
        let arrowsAndReturn: Set<SessionHotkey> = [.dialLeft, .dialRight, .dialUp, .dialDown, .dialReturn]
        var pinned = false
        var actions: [DialAction] = []
        func desired() -> Set<SessionKey> {
            SessionKeys.desired(for: capturing, keySpace: false, key: .fn, chordHeld: false, dialPinned: pinned)
        }
        registrar.apply(desired())
        let rig = NotchRig(
            dialPinned: {
                pinned = $0
                registrar.apply(desired())
            },
            perform: {
                actions.append($0)
                return true
            })
        func press(_ hotkey: SessionHotkey) throws -> SessionKeyRoute {
            let key = try #require(registrar.key(for: hotkey))
            let route = SessionKeys.route(key, dialPinned: pinned)
            if case .dial(let key) = route { rig.host.dialKey(key) }
            return route
        }

        rig.update { $0.state = .listening(.toggle, sessionID: UUID()) }
        rig.host.showControls()
        try #require(rig.host.committed == .capturingDial)
        #expect(hotkeys.registered == arrowsAndReturn.union([.escape]))

        // Use the hotkey-tagged notice without dismissing the dial through the host's own hotkey path.
        var machine = IslandMachine()
        let blocked = machine.handle(.hotkey(modelCold: false, microphoneReady: false, appName: nil))
        let blocker = try #require(blocked.notice)
        var keysAtNoticeCommit: Set<SessionHotkey>?
        rig.canvas.afterCommit = {
            keysAtNoticeCommit = hotkeys.registered
        }
        rig.host.post(blocker)
        rig.canvas.afterCommit = nil
        try #require(rig.canvas.commits.last?.content.body == .notice(blocker))
        #expect(keysAtNoticeCommit == [.escape])
        #expect(hotkeys.registered == [.escape])
        #expect(registrar.key(for: .dialReturn) == nil)
        #expect(!rig.host.pinned)
        #expect(SessionKeys.route(.escape, dialPinned: pinned) == .cancel)

        let close = try #require(rig.canvas.commits.last?.content.noticeSlots[7]?.action)
        rig.host.perform(close)
        #expect(hotkeys.registered == [.escape])
        #expect(rig.host.committed == .compactCapture(hovered: false))
        rig.host.showControls()
        #expect(hotkeys.registered == arrowsAndReturn.union([.escape]))
        #expect(try press(.dialReturn) == .dial(.activate))
        #expect(actions == [.insertNow])
        #expect(try press(.escape) == .dial(.close))
        #expect(hotkeys.registered == [.escape])
        #expect(try press(.escape) == .cancel)
    }

    private final class RecordingSessionKeys: HotkeyRegistering {
        private(set) var registered: Set<SessionHotkey> = []

        func register(_ key: SessionHotkey) -> Bool { registered.insert(key).inserted }
        func unregister(_ key: SessionHotkey) { registered.remove(key) }
    }

    // MARK: Microphone (task 10.4)

    @Test func pickingADeviceWritesThePickersValue() {
        let rig = NotchToolsRig()
        rig.devices = [
            InputDevice(name: "MacBook Pro Microphone", uid: "builtin-1", transport: .builtIn),
            InputDevice(name: "USB Microphone", uid: "usb-1", transport: .wired),
        ]
        let menu = rig.tools.microphoneMenuForDial()
        #expect(menu.item(withTitle: "Automatic")?.state == .on)
        rig.choose("USB Microphone", in: menu)
        #expect(rig.settings.microphone == .device(uid: "usb-1"))
        #expect(rig.settings.microphoneName == "USB Microphone")
        #expect(rig.defaults.string(forKey: DictationSettings.Key.microphone) == "usb-1")
        rig.choose("Automatic", in: rig.tools.microphoneMenuForDial())
        #expect(rig.settings.microphone == .automatic)
    }

    @Test func theCapturingLayoutDisablesMicrophoneWithItsReason() {
        let rig = NotchToolsRig()
        rig.devices = [InputDevice(name: "USB Microphone", uid: "usb-1", transport: .wired)]
        rig.rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.rig.update { $0.state = .listening(.pushToTalk, sessionID: UUID()) }
        let slot = DialCatalog.slots(for: rig.rig.host.dialInputs(now: 0))[5]
        #expect(slot?.id == .microphone)
        #expect(slot?.enabled == false)
        #expect(slot?.label == "Change the microphone after this dictation")
        let menu = rig.tools.microphoneMenuForDial()
        #expect(menu.items.first?.title == "Change the microphone after this dictation")
        #expect(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { !$0.isEnabled })
    }

    // MARK: One-time hints (task 13.5)

    /// The dial body's meta row last committed.
    private static func meta(_ rig: NotchRig) -> NotchContentState.Meta? {
        guard case .dial(let dial)? = rig.canvas.commits.last?.content.body else { return nil }
        return dial.meta
    }

    @Test func theFirstDialOpenShowsThePresentingHintOnce() {
        let rig = NotchToolsRig()
        rig.rig.update { $0.presentingChord = "⌃⇧⌘H" }
        _ = rig.openDial()
        #expect(Self.meta(rig.rig) == .presentingHint(chord: "⌃⇧⌘H"))
        #expect(Self.meta(rig.rig)?.text == "Presenting? ⌃⇧⌘H hides Halo")
        #expect(rig.rig.host.snapshot.presentingHintShown)
        // Closed by a click outside, then opened again: the meta row, not the hint.
        let away = rig.rig.global(x: 400, y: 400)
        rig.rig.pointer.location = away
        rig.rig.host.pointer(.leftDown, NotchPointer(location: away, buttons: 1))
        #expect(rig.dial == nil)
        _ = rig.openDial()
        guard case .text? = Self.meta(rig.rig) else {
            Issue.record("the second open showed \(String(describing: Self.meta(rig.rig)))")
            return
        }
    }

    @Test func theFirstPinnedDialShowsTheHintWithoutLosingKeyboardFocus() throws {
        let rig = NotchRig(clock: { 10 })
        rig.update { $0.presentingChord = "⌃⇧⌘H" }

        rig.host.showControls()
        let first = try #require(rig.canvas.commits.last?.content)
        #expect(first.focus == .slot(0))
        #expect(first.captionSlot == nil)
        #expect(Self.meta(rig)?.text == "Presenting? ⌃⇧⌘H hides Halo")
        #expect(rig.host.snapshot.presentingHintShown)

        rig.host.dialKey(.close)
        rig.host.showControls()
        let reopened = try #require(rig.canvas.commits.last?.content)
        #expect(reopened.contentShown)
        #expect(reopened.focus == .slot(0))
        #expect(reopened.captionSlot?.id == .start)
        #expect(Self.meta(rig) != .presentingHint(chord: "⌃⇧⌘H"))
    }

    @Test func theFirstCapturingDialShowsTheHintWithoutReplacingCaptureControls() throws {
        var actions: [DialAction] = []
        let rig = NotchRig(
            clock: { 10 },
            perform: {
                actions.append($0)
                return true
            })
        rig.update {
            $0.presentingChord = "⌃⇧⌘H"
            $0.state = .listening(.toggle, sessionID: UUID())
        }

        rig.host.showControls()
        try #require(rig.host.committed == .capturingDial)
        let first = try #require(rig.canvas.commits.last?.content)
        let dial = try #require(Self.renderedDial(rig))
        #expect(dial.meta == .presentingHint(chord: "⌃⇧⌘H"))
        #expect(rig.host.snapshot.presentingHintShown)
        #expect(first.accessibilityValue == "Listening")
        #expect(first.focus == .slot(0))
        #expect(dial.slots[0]?.label == "Insert now")
        #expect(dial.slots[1]?.label == "Pause dictation")

        rig.host.dialKey(.activate)
        rig.host.dialKey(.right)
        rig.host.dialKey(.activate)
        #expect(actions == [.insertNow, .togglePause])

        rig.host.dialKey(.close)
        rig.host.showControls()
        #expect(Self.meta(rig) == .text("Listening"))
    }

    @Test func noHintWithoutABoundChordOrOnceShown() {
        let unbound = NotchToolsRig()
        _ = unbound.openDial()
        #expect(Self.meta(unbound.rig).map { if case .text = $0 { true } else { false } } == true)
        #expect(!unbound.rig.host.snapshot.presentingHintShown)
        let shown = NotchToolsRig()
        shown.rig.update {
            $0.presentingChord = "⌃⇧⌘H"
            $0.presentingHintShown = true
        }
        _ = shown.openDial()
        #expect(Self.meta(shown.rig).map { if case .text = $0 { true } else { false } } == true)
    }

    /// Drives one dictation on the notch from the hotkey to Ready and waits until the wings have landed.
    private static func dictate(_ rig: NotchRig) async {
        let session = UUID()
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
        rig.update { $0.state = .listening(.pushToTalk, sessionID: session) }
        rig.update { $0.state = .finalizing(sessionID: session) }
        rig.update { $0.state = .inserted(.verified, appName: "Notes") }
        let deadline = ContinuousClock.now + waitLimit(.milliseconds(1_500))
        // While hidden the island tracks the dictation without drawing, so it stays `.hidden` (no Ready hold).
        while rig.host.capture != .rest, rig.host.capture != .hidden, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        rig.update { $0.state = .idle }
    }

    private static func showedTip(_ rig: NotchRig) -> Bool {
        rig.canvas.commits.contains {
            if case .notice(let notice) = $0.content.body { return notice.row == .t1 }
            return false
        }
    }

    @Test func theTipShowsAfterTheFirstNotchDictationOnly() async {
        let defaults = NotchRig.scratchDefaults()
        let rig = NotchRig(tipChord: "⌃⇧⌘N", defaults: defaults)
        await Self.dictate(rig)
        #expect(Self.showedTip(rig))
        #expect(rig.notices.queue.tipShown)
        #expect(defaults.bool(forKey: DictationSettings.Key.tipShown))
        rig.notices.close()
        rig.canvas.commits = []
        await Self.dictate(rig)
        #expect(!Self.showedTip(rig))
        // A relaunch reads the stored flag: still once ever.
        let relaunched = NotchRig(tipChord: "⌃⇧⌘N", defaults: defaults)
        await Self.dictate(relaunched)
        #expect(!Self.showedTip(relaunched))
    }

    @Test func theTipNeverShowsWhilePresenting() async {
        let defaults = NotchRig.scratchDefaults()
        let rig = NotchRig(tipChord: "⌃⇧⌘N", defaults: defaults)
        rig.update { $0.hide = .hiddenWhilePresenting }
        await Self.dictate(rig)
        #expect(!Self.showedTip(rig))
        #expect(!rig.notices.queue.tipShown)
        #expect(!defaults.bool(forKey: DictationSettings.Key.tipShown))
    }
}
