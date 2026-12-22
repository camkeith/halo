import AppKit
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The status item's dictation items and button (add-dictation design.md D11, D14), built from fixed values and a
/// fixed `ShortcutLookup`. Notice tests drive the real menu without opening it or requesting permissions.
@Suite @MainActor struct StatusItemTests {
    typealias Content = StatusItemController.Content
    typealias Dictation = StatusItemController.Dictation
    typealias Meeting = StatusItemController.Meeting

    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    static let session = UUID()
    static let ultraReady = SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [])
    static let transcript = LastTranscript(text: "words", language: .en, time: now, cancelled: false)
    static let chords = ShortcutLookup.fixed(menuKeys: [
        .pasteLastTranscript: MenuKeyEquivalent(keyEquivalent: "v", modifierMask: [.control, .command]),
        .copyLastTranscript: MenuKeyEquivalent(keyEquivalent: "c", modifierMask: [.control, .command]),
    ])

    /// A menu with every dictation command attached, updated with `dictation`.
    static func menu(
        _ dictation: Dictation, meeting: Meeting? = Meeting(), attention: Bool = false,
        shortcuts: ShortcutLookup = chords, subtitle: String? = nil
    ) -> StatusItemController.Menu {
        let menu = StatusItemController.Menu()
        menu.subtitle = subtitle
        menu.actions = StatusItemController.Actions(
            start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false })
        menu.update(
            layout: .make(attention: attention, onboardingComplete: true), onboardingComplete: true,
            content: Content.make(dictation, meeting: meeting), shortcuts: shortcuts)
        menu.menu.update()
        return menu
    }

    /// The visible items' titles without Option held (alternates left out), "-" for a separator.
    static func titles(_ menu: StatusItemController.Menu) -> [String] {
        menu.menu.items.filter { !$0.isHidden && !$0.isAlternate }.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    static let tail = ["-", "Open Halo", "Settings…", "Keyboard Shortcuts…", "Diagnostics…", "-", "Quit Halo"]

    @MainActor private final class Clock {
        var now: TimeInterval = 10
    }

    @Test func idle() {
        let menu = Self.menu(Dictation(engine: .ultra))
        #expect(
            Self.titles(menu)
                == [
                    "Start Dictation", "Paste Last Transcript", "Copy Last Transcript",
                    "Teach Halo the Selected Word", "Record Meeting", "Parakeet Ultra · On this Mac",
                ] + Self.tail)
        let content = Content.make(Dictation())
        #expect(content.imageName == "halo-menubar-18")
        #expect(content.accessibilityLabel == "Halo")
    }

    @Test func listeningHandsFree() {
        let dictation = Dictation(state: .listening(.handsFree, sessionID: Self.session), engine: .ultra)
        #expect(
            Self.titles(Self.menu(dictation))
                == [
                    "Insert Now", "Pause Dictation", "Cancel Dictation", "Paste Last Transcript",
                    "Copy Last Transcript", "Teach Halo the Selected Word", "Record Meeting",
                    "Parakeet Ultra · On this Mac",
                ] + Self.tail)
        let content = Content.make(dictation)
        #expect(content.imageName == "halo-menubar-listening-18")
        #expect(content.accessibilityLabel == "Halo, listening")
        let command = Dictation(
            state: .listening(.pushToTalk, sessionID: Self.session), isCommand: true, engine: .ultra)
        #expect(Content.make(command).accessibilityLabel == "Halo, listening for a command")
    }

    @Test func paused() {
        let dictation = Dictation(state: .paused(.toggle, sessionID: Self.session), engine: .ultra)
        #expect(Self.titles(Self.menu(dictation)).prefix(3) == ["Insert Now", "Resume Dictation", "Cancel Dictation"])
        let content = Content.make(dictation)
        #expect(content.imageName == "halo-menubar-18")
        #expect(content.accessibilityLabel == "Halo, paused")
    }

    @Test func pushToTalkListeningOffersNoPause() {
        let dictation = Dictation(state: .listening(.pushToTalk, sessionID: Self.session))
        #expect(Self.titles(Self.menu(dictation)).prefix(2) == ["Insert Now", "Cancel Dictation"])
        #expect(Content.make(dictation).imageName == "halo-menubar-listening-18")
    }

    @Test func heardNothingOffersItsCatalogActionAfterClosing() throws {
        let clock = Clock()
        var calls = 0
        var deps = NoticeCenter.Dependencies()
        deps.clock = { clock.now }
        deps.announce = { _ in }
        deps.defaults = NotchRig.scratchDefaults()
        deps.effects.chooseMicrophone = { calls += 1 }
        let center = NoticeCenter(deps)
        let status = Self.statusController()
        center.status = status
        center.dictationEnded(.failed(.nothingHeard), sessionID: Self.session, context: .init())
        center.close()

        let menu = status.preparedMenu()
        menu.update()
        #expect(status.menu.noticeItem.title == "Halo heard nothing. Check the microphone.")
        let action = try #require(menu.items.first { $0.title == "Choose a microphone" && !$0.isHidden })
        #expect(action.isEnabled)
        menu.performActionForItem(at: menu.index(of: action))
        #expect(calls == 1)

        clock.now = 130
        menu.performActionForItem(at: menu.index(of: action))
        #expect(calls == 1)
        center.apply(center.queue.conditions)
        status.update(dictation: .init(state: .failed(.nothingHeard)))
        #expect(status.menu.noticeItem.isHidden && action.isHidden)
    }

    @Test func toastModeKeepsTransientNoticesOutOfTheMenu() throws {
        var deps = NoticeCenter.Dependencies()
        deps.clock = { 10 }
        deps.announce = { _ in }
        deps.defaults = NotchRig.scratchDefaults()
        let center = NoticeCenter(deps)
        let status = Self.statusController()
        let toast = NoticeCenterTests.FakeToast()
        center.status = status
        center.toast = toast

        var conditions = center.queue.conditions
        conditions.presenting = true
        center.apply(conditions)
        center.post(NoticeCatalog.d3())
        #expect(status.menu.noticeItem.isHidden)
        #expect(toast.shown == nil)

        conditions.presenting = false
        center.apply(conditions)
        let notice = NoticeCatalog.b2(device: "Synthetic input")
        center.post(notice)
        #expect(toast.shown?.notice == notice)
        #expect(status.menu.noticeItem.isHidden)

        conditions.presenting = true
        center.apply(conditions)
        #expect(toast.shown == nil)
        let menu = status.preparedMenu()
        menu.update()
        let verb = try #require(notice.action?.verb)
        #expect(!menu.items.contains { $0.title == verb && !$0.isHidden })
    }

    @Test func buriedStatusItemRoutesDictationAndAttentionThroughTheMenu() {
        var dictations: [String?] = []
        var pasted = 0
        var diagnostics = 0
        var main = 0
        var deps = NoticeCenter.Dependencies()
        deps.clock = { 10 }
        deps.announce = { _ in }
        deps.defaults = NotchRig.scratchDefaults()
        deps.effects.openDictations = { dictations.append($0) }
        deps.effects.pasteLast = { _ in pasted += 1 }
        let center = NoticeCenter(deps)
        let status = Self.statusController(openWindow: { main += 1 }, openDiagnostics: { diagnostics += 1 })
        center.status = status
        status.update(attention: true, onboardingComplete: true)
        center.post(NoticeCatalog.h1())
        center.dictationEnded(
            .failed(.copiedInstead(.couldNotType, appName: "Notes")), sessionID: Self.session,
            context: .init(saved: true))
        center.close()
        center.statusItemHidden = true

        let menu = status.preparedMenu()
        menu.update()
        #expect(dictations.isEmpty && main == 0)
        #expect(status.menu.noticeItem.isEnabled)
        menu.performActionForItem(at: menu.index(of: status.menu.noticeItem))
        menu.performActionForItem(at: menu.index(of: status.menu.leadItem))
        #expect(dictations == [DictationHistory.key(Self.session)])
        #expect(pasted == 0 && main == 1 && diagnostics == 0)

        center.statusItemHidden = false
        menu.performActionForItem(at: menu.index(of: status.menu.leadItem))
        #expect(main == 1 && diagnostics == 1)
    }

    private static func statusController(
        openWindow: @escaping () -> Void = {}, openDiagnostics: @escaping () -> Void = {}
    ) -> StatusItemController {
        let status = StatusItemController(
            openWindow: openWindow, openOnboarding: {}, openDiagnostics: openDiagnostics, menuWillShow: {})
        status.attach(
            .init(start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false }), shortcuts: .fixed())
        return status
    }

    @Test func keptCancelCanStillBePasted() {
        var kept = Self.transcript
        kept.cancelled = true
        let menu = Self.menu(Dictation(transcript: kept))
        #expect(menu.pasteItem.isEnabled)
        #expect(menu.noticeItem.isHidden)
    }

    @Test func nothingStoredDisablesPasteAndCopy() {
        let empty = Self.menu(Dictation())
        #expect(!empty.pasteItem.isEnabled)
        #expect(!empty.copyItem.isEnabled)
        let stored = Self.menu(Dictation(transcript: Self.transcript))
        #expect(stored.pasteItem.isEnabled)
        #expect(stored.copyItem.isEnabled)
    }

    /// add-personalization D13: the item is there with its hint and recorded chord, enabled when there is an app
    /// to read the word from, and it runs Teach Halo.
    @Test func teachHaloItemFollowsTheFrontmostApp() {
        var taught = 0
        var readable = true
        let menu = StatusItemController.Menu()
        menu.actions = StatusItemController.Actions(
            start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false }, teachHalo: { taught += 1 },
            canTeach: { readable })
        let chords = ShortcutLookup.fixed(menuKeys: [
            .teachHalo: MenuKeyEquivalent(keyEquivalent: "t", modifierMask: [.control, .option])
        ])
        menu.update(
            layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
            content: Content.make(Dictation()), shortcuts: chords)
        menu.menu.update()
        #expect(!menu.teachItem.isHidden)
        #expect(menu.teachItem.isEnabled)
        #expect(menu.teachItem.toolTip == "In apps Halo can't read, copy the word first.")
        #expect(menu.teachItem.keyEquivalent == "t")
        readable = false
        menu.menu.update()
        #expect(!menu.teachItem.isEnabled)
        readable = true
        menu.menu.update()
        menu.menu.performActionForItem(at: menu.menu.index(of: menu.teachItem))
        #expect(taught == 1)
        #expect(!TeachHaloWiring.canTeach(nil))
        let halo = FrontmostApp(
            pid: ProcessInfo.processInfo.processIdentifier, bundleID: "io.github.camkeith.halo.dev", name: "Halo",
            bundleURL: nil)
        #expect(!TeachHaloWiring.canTeach(halo))
        #expect(
            TeachHaloWiring.canTeach(FrontmostApp(pid: 1, bundleID: "com.apple.Notes", name: "Notes", bundleURL: nil)))
    }

    /// The "as Spoken" alternates (add-dictation-cleanup D9): each directly after its primary with Option added to
    /// the primary's chord, enabled exactly when the primary is, and sending the raw-words action.
    @Test func asSpokenAlternatesFollowTheirPrimaries() {
        for (dictation, shortcuts) in [
            (Dictation(transcript: Self.transcript), Self.chords), (Dictation(), Self.chords),
            (Dictation(transcript: Self.transcript), ShortcutLookup.fixed()),
            (Dictation(transcript: Self.transcript), SettingsFixtures.customShortcuts),
        ] {
            let menu = Self.menu(dictation, shortcuts: shortcuts)
            let items = menu.menu.items
            for (primary, alternate, title) in [
                (menu.pasteItem, menu.pasteSpokenItem, "Paste Last Transcript as Spoken"),
                (menu.copyItem, menu.copySpokenItem, "Copy Last Transcript as Spoken"),
            ] {
                let index = items.firstIndex(of: primary)
                #expect(index.map { items[$0 + 1] } == alternate)
                #expect(alternate.title == title)
                #expect(alternate.isAlternate)
                #expect(!primary.isAlternate)
                #expect(!alternate.isHidden)
                #expect(alternate.keyEquivalent == primary.keyEquivalent)
                #expect(alternate.keyEquivalentModifierMask != primary.keyEquivalentModifierMask)
                #expect(alternate.keyEquivalentModifierMask.isSuperset(of: primary.keyEquivalentModifierMask))
                #expect(alternate.isEnabled == primary.isEnabled)
                #expect(alternate.isEnabled == (dictation.transcript != nil))
            }
        }
        #expect(Self.menu(Dictation(), shortcuts: .fixed()).pasteSpokenItem.keyEquivalentModifierMask == .option)
        #expect(Self.menu(Dictation()).pasteSpokenItem.keyEquivalentModifierMask == [.control, .command, .option])
        // A recorded ⌃⌥V already holds Option: the alternate adds Shift so AppKit still folds it (review finding 10).
        #expect(
            Self.menu(Dictation(), shortcuts: SettingsFixtures.customShortcuts).pasteSpokenItem
                .keyEquivalentModifierMask == [.control, .option, .shift])
    }

    /// The alternates send the raw-words actions; the primaries keep the cleaned ones.
    @Test func asSpokenAlternatesPasteAndCopyTheRawWords() {
        var calls: [String] = []
        let menu = Self.menu(Dictation(transcript: Self.transcript))
        menu.actions = StatusItemController.Actions(
            start: {}, stop: {}, togglePause: {}, pasteLast: { calls.append("paste") },
            copyLast: {
                calls.append("copy")
                return true
            }, pasteLastAsSpoken: { calls.append("pasteSpoken") },
            copyLastAsSpoken: {
                calls.append("copySpoken")
                return true
            })
        for item in [menu.pasteItem, menu.pasteSpokenItem, menu.copyItem, menu.copySpokenItem] {
            menu.menu.performActionForItem(at: menu.menu.index(of: item))
        }
        #expect(calls == ["paste", "pasteSpoken", "copy", "copySpoken"])
    }

    @Test func attentionLeadsAndDiagnosticsHides() {
        let titles = Self.titles(Self.menu(Dictation(), attention: true))
        #expect(titles.first == "Halo Needs Attention")
        #expect(titles[1] == "Start Dictation")
        #expect(!titles.contains("Diagnostics…"))
    }

    @Test func engineLine() {
        let ready = Content.make(Dictation(engine: .ultra))
        #expect(ready.engineLine == "Parakeet Ultra · On this Mac")
        #expect(Content.make(Dictation()).engineLine == "Speech model not ready")
    }

    /// Apple Speech serves English while Parakeet Ultra loads, so the launch status already has an engine; the app keeps
    /// asking while Ultra loads, or the menu would say Apple Speech for the whole session (QA DIAG-5, bar-notch F9).
    @Test func speechStatusSettlesOnlyOnceNothingLoads() {
        let appleWhileUltraLoads = SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: [.en])
        #expect(appleWhileUltraLoads.engine(for: .en) == .appleSpeech)
        #expect(AppDelegate.speechStatusIsSettling(appleWhileUltraLoads, language: .en))
        #expect(!AppDelegate.speechStatusIsSettling(Self.ultraReady, language: .en))
        let nothing = SpeechServiceStatus(engines: [.ultra: .notInstalled], appleLanguages: [])
        #expect(AppDelegate.speechStatusIsSettling(nothing, language: .en))
        let appleOnly = SpeechServiceStatus(engines: [.ultra: .notInstalled], appleLanguages: [.en])
        #expect(!AppDelegate.speechStatusIsSettling(appleOnly, language: .en))
    }

    @Test func chordsComeFromTheLookup() {
        let menu = Self.menu(Dictation(transcript: Self.transcript))
        #expect(menu.pasteItem.keyEquivalent == "v")
        #expect(menu.pasteItem.keyEquivalentModifierMask == [.control, .command])
        #expect(menu.copyItem.keyEquivalent == "c")
        #expect(menu.copyItem.keyEquivalentModifierMask == [.control, .command])
        let none = Self.menu(Dictation(), shortcuts: .fixed())
        #expect(none.pasteItem.keyEquivalent == "")
        #expect(none.copyItem.keyEquivalentModifierMask == [])
    }

    /// Writing keeps Cancel Dictation, which keeps the words for Paste Last (the dial's Don't insert).
    @Test func writingOffersCancelOnly() {
        let dictation = Dictation(state: .finalizing(sessionID: Self.session))
        #expect(Self.titles(Self.menu(dictation)).prefix(2) == ["Start Dictation", "Cancel Dictation"])
    }

    /// Insert Now inserts (the toggle's stop), Cancel Dictation cancels.
    @Test func insertNowAndCancelRunTheirActions() {
        var calls: [String] = []
        let menu = Self.menu(Dictation(state: .listening(.handsFree, sessionID: Self.session)))
        menu.actions = StatusItemController.Actions(
            start: { calls.append("start") }, stop: { calls.append("stop") }, togglePause: {}, pasteLast: {},
            copyLast: { false }, insertNow: { calls.append("insertNow") }, cancelDictation: { calls.append("cancel") })
        for item in [menu.dictationItem, menu.cancelItem] {
            menu.menu.performActionForItem(at: menu.menu.index(of: item))
        }
        #expect(calls == ["insertNow", "cancel"])
    }

    @Test func withoutDictationOnlyTheLayoutShows() {
        let menu = StatusItemController.Menu()
        menu.update(
            layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
            content: Content(), shortcuts: .fixed())
        #expect(Self.titles(menu) == Self.tail)
    }
    // MARK: No text field (add-dictation-history D13, task 9.3)

    @Test func noTextFieldSaysWhereTheWordsWentForEachKeepSetting() {
        let outcome = DictationOutcome.failed(.copiedInstead(.noTextField, appName: nil))
        for keep in [true, false] {
            #expect(
                NoticeMapping.notice(for: outcome, context: .init(saved: keep))
                    == (keep ? NoticeCatalog.d2() : NoticeCatalog.d3()))
        }
        // The bar draws a failure's notice from `NoticeCenter`, not from the state.
        let state = DictationState.failed(.copiedInstead(.noTextField, appName: nil))
        #expect(FloatingBarStateMap.inputKind(state) == .idle)
    }

    /// A no-field dictation that also went into today's note says so, with Open Today (add-notes-editor D17).
    @Test func noTextFieldNamesTodayWhenTheWordsWentThere() throws {
        let outcome = DictationOutcome.failed(.copiedInstead(.noTextField, appName: nil))
        for keep in [true, false] {
            let notice = try #require(
                NoticeMapping.notice(for: outcome, context: .init(saved: keep, savedToToday: true)))
            #expect(notice.detail == (keep ? "Saved to Dictations and Today." : "Saved to Today."))
            #expect(notice.action?.effect == .openToday)
            #expect(notice.action?.verb == "Open Today")
        }
    }

    // MARK: Recovered dictations (add-dictation-history D4, task 9.2)

    /// A recovery store that recovered one dictation and cannot transcribe it, so the flag stays set.
    struct OneRecovered: DictationRecoveryStore {
        var lastRecoveryCounts: DictationRecoveryCounts { DictationRecoveryCounts(recovered: 1, empty: 0) }
        func recoveredDictationIDs() async throws -> [String] { ["older", "newest"] }
        func dictation(id: String) async throws -> DictationRecord? { nil }
        func readSamples(recordingID: String) async throws -> [Float] { [] }
        func setDictationText(id: String, fields: DictationTextFields, audioExpiresAt: Date?) async throws -> Bool {
            false
        }
    }

    /// Open Today shows once Notes ship and the library is open, and opens today's note (add-notes-editor D16).
    @Test func openTodayFollowsItsAction() {
        let menu = StatusItemController.Menu()
        #expect(menu.todayItem.isHidden)
        #expect(!menu.validateMenuItem(menu.todayItem))
        #expect(menu.menu.items.contains(menu.todayItem))

        let count = CallCount()
        menu.openToday = { count.value += 1 }
        #expect(!menu.todayItem.isHidden)
        #expect(menu.validateMenuItem(menu.todayItem))
        #expect(menu.todayItem.title == "Open Today")
        if let action = menu.todayItem.action { _ = menu.perform(action) }
        #expect(count.value == 1)
        let open = menu.menu.index(of: menu.openItem)
        #expect(menu.menu.index(of: menu.todayItem) == open + 1)
    }

    @Test func recoveredDictationsIsHiddenByDefault() {
        let menu = Self.menu(Dictation(engine: .ultra))
        #expect(menu.recoveredItem.isHidden)
        #expect(!Self.titles(menu).contains("Recovered Dictations"))
    }

    @Test func recoveredDictationsOpensTheNewestRecoveredItem() async {
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let recovery = DictationRecovery(
            store: OneRecovered(), retry: DictationRetry(speech: ScriptedSpeech([]).transcriber, status: { nil }),
            history: history, settings: temporaryHistorySettings())
        await recovery.run()
        #expect(recovery.hasUnseenRecovered)
        let menu = Self.menu(
            Dictation(
                engine: .ultra,
                recoveredID: recovery.hasUnseenRecovered ? recovery.newestRecoveredID : nil))
        #expect(!menu.recoveredItem.isHidden)
        #expect(Self.titles(menu).first == "Recovered Dictations")
        var requested: [String] = []
        menu.openRecovered = { requested.append($0) }
        menu.menu.performActionForItem(at: menu.menu.index(of: menu.recoveredItem))
        #expect(requested == ["newest"])

        // The window opens on Dictations with that item open, and showing Dictations clears the flag.
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        library.host.dictationsShown = { recovery.markSeen() }
        library.showDictations(selecting: requested[0])
        #expect(library.state.destination == .section(.dictations))
        #expect(library.state.path == [.item(.dictation, "newest")])
        #expect(!recovery.hasUnseenRecovered)
    }

    @Test func deletingRecoveredMenuTargetsSelectsASurvivorUntilNoneRemain() async {
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let recovery = DictationRecovery(
            store: OneRecovered(), retry: DictationRetry(speech: ScriptedSpeech([]).transcriber, status: { nil }),
            history: history, settings: temporaryHistorySettings())
        await recovery.run()
        recovery.dictationsDeleted(["unrelated"])
        #expect(recovery.hasUnseenRecovered)
        #expect(recovery.newestRecoveredID == "newest")

        recovery.dictationsDeleted(["newest"])
        #expect(recovery.hasUnseenRecovered)
        #expect(recovery.newestRecoveredID == "older")

        recovery.dictationsDeleted(["older"])
        #expect(!recovery.hasUnseenRecovered)
        #expect(recovery.newestRecoveredID == nil)
    }

    @Test func choosingDictationsInTheSidebarClearsTheFlag() async {
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let recovery = DictationRecovery(
            store: OneRecovered(), retry: DictationRetry(speech: ScriptedSpeech([]).transcriber, status: { nil }),
            history: history, settings: temporaryHistorySettings())
        await recovery.run()
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        library.host.dictationsShown = { recovery.markSeen() }
        library.state.select(.section(.home))
        #expect(recovery.hasUnseenRecovered)
        // The sidebar's selection binding writes the destination.
        library.state.select(.section(.dictations))
        #expect(!recovery.hasUnseenRecovered)
    }

    // MARK: Meetings (add-meeting-capture D18)

    static let recordChord = MenuKeyEquivalent(keyEquivalent: "r", modifierMask: [.option, .command])
    static let meetingChords = ShortcutLookup.fixed(menuKeys: [.recordMeeting: recordChord])

    @Test func meetingHeaderLeadsTheMenuDisabled() {
        let meeting = Meeting(activity: .recording("m1"), elapsedMilliseconds: 724_400)
        let menu = Self.menu(Dictation(engine: .ultra), meeting: meeting, shortcuts: Self.meetingChords)
        let first = menu.menu.items.first { !$0.isHidden }
        #expect(first === menu.meetingHeaderItem)
        #expect(first?.title == "Recording 0:12:04")
        #expect(first?.attributedTitle?.string == "Recording 0:12:04")
        #expect(first?.isEnabled == false)
        #expect(!menu.validateMenuItem(menu.meetingHeaderItem))
        let timerFont = first?.attributedTitle?.attribute(.font, at: 10, effectiveRange: nil) as? NSFont
        #expect(timerFont?.familyName == "Martian Mono")
        let paused = Self.menu(
            Dictation(engine: .ultra), meeting: Meeting(activity: .paused("m1"), elapsedMilliseconds: 724_400))
        #expect(paused.meetingHeaderItem.title == "Paused 0:12:04")
        #expect(!paused.meetingHeaderItem.isHidden)
    }

    @Test func recordMeetingCarriesTheShortcut() {
        let menu = Self.menu(Dictation(engine: .ultra), shortcuts: Self.meetingChords)
        #expect(menu.meetingHeaderItem.isHidden)
        #expect(menu.recordItem.title == "Record Meeting")
        #expect(!menu.recordItem.isHidden)
        #expect(menu.recordItem.keyEquivalent == "r")
        #expect(menu.recordItem.keyEquivalentModifierMask == [.option, .command])
        #expect(menu.meetingPauseItem.isHidden)
        #expect(menu.openMeetingItem.isHidden)
        #expect(menu.offerItem.isHidden)
        // No library, no coordinator: no meeting item to click.
        #expect(Self.menu(Dictation(engine: .ultra), meeting: nil).recordItem.isHidden)
    }

    @Test func stopPauseAndOpenWhileRecording() {
        let menu = Self.menu(
            Dictation(engine: .ultra), meeting: Meeting(activity: .recording("m1"), elapsedMilliseconds: 1_000)
        )
        let titles = Self.titles(menu)
        #expect(titles.first == "Recording 0:00:01")
        #expect(titles.contains("Stop Recording Meeting"))
        #expect(menu.recordItem.accessibilityLabel() == "Stop recording meeting")
        #expect(titles.contains("Pause Meeting"))
        #expect(titles.contains("Open Meeting"))
        #expect(!titles.contains("Record Meeting"))
        let paused = Self.titles(
            Self.menu(Dictation(engine: .ultra), meeting: Meeting(activity: .paused("m1"))))
        #expect(paused.contains("Resume Meeting"))
        #expect(paused.contains("Stop Recording Meeting"))
    }

    /// Mark Moment shows its chord only while a meeting records: the chord is Halo's only then (add-notch-meetings
    /// D14), and a paused meeting has no moment to mark.
    @Test func markMomentOnlyWhileRecording() {
        let chord = MenuKeyEquivalent(keyEquivalent: "b", modifierMask: [.option, .command])
        let chords = ShortcutLookup.fixed(menuKeys: [.markMoment: chord])
        let recording = Self.menu(
            Dictation(engine: .ultra), meeting: Meeting(activity: .recording("m1")), shortcuts: chords)
        #expect(!recording.markItem.isHidden && recording.markItem.title == "Mark Moment")
        #expect(recording.markItem.keyEquivalent == "b")
        #expect(recording.markItem.keyEquivalentModifierMask == [.option, .command])
        for meeting in [Meeting(activity: .paused("m1")), Meeting(), Meeting(activity: .processing("m1")), nil] {
            let menu = Self.menu(Dictation(engine: .ultra), meeting: meeting, shortcuts: chords)
            #expect(menu.markItem.isHidden)
            #expect(menu.markItem.representedObject == nil)
        }
    }

    /// The live captions card's item shows only while a meeting is open and names what it does (add-notch-meetings D13).
    @Test func liveCaptionsItemWhileAMeetingIsOpen() {
        for activity in [MeetingActivity.recording("m1"), .paused("m1")] {
            let off = Self.titles(Self.menu(Dictation(engine: .ultra), meeting: Meeting(activity: activity)))
            #expect(off.contains("Show Live Captions") && !off.contains("Hide Live Captions"))
            let on = Self.titles(
                Self.menu(Dictation(engine: .ultra), meeting: Meeting(activity: activity, captionsOn: true)))
            #expect(on.contains("Hide Live Captions") && !on.contains("Show Live Captions"))
        }
        for meeting in [Meeting(captionsOn: true), Meeting(activity: .processing("m1")), nil] {
            #expect(Self.menu(Dictation(engine: .ultra), meeting: meeting).captionsItem.isHidden)
        }
    }

    /// #195: the menu bar item keeps a recording indicator of its own, the meeting's timer beside the mark, from
    /// start to stop: through a dictation (which takes the capture dot and the label's lead) and while presenting.
    @Test func theMeetingTimerStaysBesideTheMarkThroughADictationAndPresenting() {
        let recording = Meeting(activity: .recording("m1"), elapsedMilliseconds: 724_400)
        let listening = Dictation(state: .listening(.handsFree, sessionID: Self.session), engine: .ultra)
        let during = Content.make(listening, meeting: recording)
        #expect(during.meetingTimer == "0:12:04")
        #expect(during.imageName == Content.listeningImage)
        #expect(during.accessibilityLabel == "Halo, listening, recording a meeting")
        let paused = Content.make(
            Dictation(engine: .ultra), meeting: Meeting(activity: .paused("m1"), elapsedMilliseconds: 724_400))
        #expect(paused.meetingTimer == "0:12:04")
        #expect(Content.make(listening, meeting: Meeting()).meetingTimer == nil)
        #expect(Content.make(Dictation(), meeting: Meeting(activity: .processing("m1"))).meetingTimer == nil)

        let status = Self.statusController()
        status.update(dictation: listening, meeting: recording)
        status.setPresentingBadge(true)
        #expect(status.buttonTitle == "0:12:04")
        status.update(dictation: Dictation(engine: .ultra), meeting: Meeting())
        #expect(status.buttonTitle == "")
        #expect(StatusItemController.buttonTitle(hasImage: false, meetingTimer: "0:00:05") == "Halo 0:00:05")
    }

    /// Clicks each meeting item on a menu drawn from `meeting` and returns what it sent.
    private static func clickMeetingItems(_ meeting: Meeting) -> [String] {
        var sent: [String] = []
        let menu = StatusItemController.Menu()
        menu.actions = StatusItemController.Actions(
            start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false },
            openMeeting: { sent.append("open") }, startMeeting: { sent.append("start") },
            stopMeeting: {
                sent.append("stop")
                return true
            }, pauseMeeting: { sent.append("pause") },
            resumeMeeting: { sent.append("resume") },
            recordOfferedCall: { pid, app in sent.append("offer \(pid.map(String.init) ?? "-") \(app)") },
            showCaptions: { sent.append("captions \($0)") }, markMoment: { sent.append("mark") })
        menu.update(
            layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
            content: Content.make(Dictation(), meeting: meeting), shortcuts: Self.chords)
        for item in [
            menu.recordItem, menu.meetingPauseItem, menu.openMeetingItem, menu.offerItem, menu.markItem,
            menu.captionsItem,
        ] {
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        return sent
    }

    /// add-notch-meetings D8: each meeting item acts only in the state it names, so a click on a menu drawn before
    /// the meeting changed never undoes it. Stop never starts, Pause never resumes, and the offer names its call.
    @Test func meetingItemsActOnlyInTheStateTheyName() {
        #expect(
            Self.clickMeetingItems(Meeting(activity: .recording("m1")))
                == ["stop", "pause", "open", "mark", "captions true"])
        #expect(
            Self.clickMeetingItems(Meeting(activity: .paused("m1"), captionsOn: true))
                == ["stop", "resume", "open", "captions false"])
        #expect(Self.clickMeetingItems(Meeting(offerAppName: "Zoom", offerPID: 900)) == ["start", "offer 900 Zoom"])
        #expect(Self.clickMeetingItems(Meeting(offerAppName: "Zoom")) == ["start", "offer - Zoom"])
        #expect(Self.clickMeetingItems(Meeting(activity: .processing("m1"))) == ["start"])
    }

    /// An auto-stop while the menu is open never turns the Stop under the pointer into Record: the meeting items keep
    /// what they said and do until the menu closes; the header's timer still moves (add-notch-meetings D8).
    @Test func anOpenMenuKeepsItsMeetingItemsThroughAnAutoStop() {
        var sent: [String] = []
        let menu = StatusItemController.Menu()
        menu.actions = StatusItemController.Actions(
            start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false },
            startMeeting: { sent.append("start") },
            stopMeeting: {
                sent.append("stop")
                return false
            }, pauseMeeting: { sent.append("pause") }, resumeMeeting: { sent.append("resume") })
        func show(_ meeting: Meeting) {
            menu.update(
                layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
                content: Content.make(Dictation(), meeting: meeting), shortcuts: Self.chords)
        }
        show(Meeting(activity: .recording("m1"), elapsedMilliseconds: 1_000))
        menu.isOpen = true
        show(Meeting(activity: .recording("m1"), elapsedMilliseconds: 2_000))
        #expect(menu.meetingHeaderItem.title == "Recording 0:00:02")
        show(Meeting(activity: .processing("m1")))
        #expect(menu.recordItem.title == "Stop Recording Meeting")
        #expect(!menu.meetingPauseItem.isHidden)
        for item in [menu.recordItem, menu.meetingPauseItem] {
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        #expect(sent == ["stop", "pause"], "the stale items stop and pause, which do nothing now; nothing starts")
        menu.isOpen = false
        show(Meeting(activity: .processing("m1")))
        #expect(menu.recordItem.title == "Record Meeting")
        #expect(menu.meetingPauseItem.isHidden)
    }

    @Test func offerItemWhileACallIsOffered() {
        let menu = Self.menu(Dictation(engine: .ultra), meeting: Meeting(offerAppName: "Zoom"))
        #expect(!menu.offerItem.isHidden)
        #expect(menu.offerItem.title == "Record Zoom call")
        let recording = Self.menu(
            Dictation(engine: .ultra), meeting: Meeting(activity: .recording("m1"), offerAppName: "Zoom"))
        #expect(recording.offerItem.isHidden)
    }

    @Test func captureDotWhileRecordingIsNeverGold() throws {
        let recording = Content.make(Dictation(), meeting: Meeting(activity: .recording("m1")))
        #expect(recording.imageName == Content.listeningImage)
        #expect(recording.accessibilityLabel == "Halo, recording a meeting")
        let paused = Content.make(Dictation(), meeting: Meeting(activity: .paused("m1")))
        #expect(paused.imageName == Content.plainImage)
        // The dot is in a template image, which macOS draws in the menu bar's own color: every pixel is gray.
        for name in [Content.listeningImage, Content.listeningImage + "@2x"] {
            let url = try #require(Bundle.main.url(forResource: name, withExtension: "png"))
            let rep = try #require(NSBitmapImageRep(data: try Data(contentsOf: url)))
            var colored = 0
            for x in 0..<rep.pixelsWide {
                for y in 0..<rep.pixelsHigh {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0
                    else { continue }
                    let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                    if (channels.max() ?? 0) - (channels.min() ?? 0) > 0.02 { colored += 1 }
                }
            }
            #expect(colored == 0)
        }
    }

    /// Ask's rows (add-ask D7): Ask Halo…, Continue: {title} only while Quick Ask holds a hidden chat, and the
    /// running row only after 30 s of work.
    @Test func askRowsShowContinueAndTheRunningCountAfterThirtySeconds() {
        let menu = StatusItemController.Menu()
        var continued: [String] = []
        var summons = 0
        var opened = 0
        var held: (id: String, title: String)? = nil
        menu.installQuickAsk(
            shortcut: nil, lookup: .fixed(),
            actions: .init(
                summon: { summons += 1 }, continueChat: { held }, openChat: { continued.append($0) },
                openAsk: { opened += 1 }))
        let askIndex = menu.menu.indexOfItem(withTitle: "Ask Halo…")
        #expect(askIndex >= 0)
        menu.refreshAskRows()
        #expect(menu.continueItem.isHidden)
        #expect(menu.askRunningItem.isHidden)

        held = ("chat-1", "Pricing review")
        menu.refreshAskRows()
        #expect(!menu.continueItem.isHidden)
        #expect(menu.continueItem.title == "Continue: Pricing review")
        menu.menu.performActionForItem(at: menu.menu.index(of: menu.continueItem))
        #expect(continued == ["chat-1"])

        let start = Date(timeIntervalSince1970: 1_000)
        menu.setAskActivity(["a": .writing(since: start), "b": .queued(position: 1, predecessor: "a")], now: start)
        #expect(menu.askRunningItem.isHidden)
        menu.refreshAskRows(now: start.addingTimeInterval(29))
        #expect(menu.askRunningItem.isHidden)
        menu.refreshAskRows(now: start.addingTimeInterval(30))
        #expect(!menu.askRunningItem.isHidden)
        #expect(menu.askRunningItem.title == "Writing in 1 chat, 1 waiting")
        menu.menu.performActionForItem(at: menu.menu.index(of: menu.askRunningItem))
        #expect(opened == 1)
        menu.setAskActivity([:], now: start.addingTimeInterval(31))
        #expect(menu.askRunningItem.isHidden)
        menu.menu.performActionForItem(at: askIndex)
        #expect(summons == 1)
    }

    @Test func askRunningTitleWording() {
        let now = Date()
        typealias M = StatusItemController.Menu
        #expect(M.askRunningTitle([:]) == nil)
        #expect(M.askRunningTitle(["a": .writing(since: now)]) == "Writing in 1 chat")
        #expect(M.askRunningTitle(["a": .writing(since: now), "b": .writing(since: now)]) == "Writing in 2 chats")
        #expect(M.askRunningTitle(["a": .waitingForModel]) == "1 chat waiting")
    }

    // MARK: Keys in the menu bar menu (add-onboarding-shortcuts D13, task 8.2)

    static let pause = MenuKeyEquivalent(keyEquivalent: " ", modifierMask: [.control, .shift])
    static let toggle = MenuKeyEquivalent(keyEquivalent: "d", modifierMask: [.control, .option])

    /// The subtitle the sheet names for `key` and `behavior`, as the app sets it.
    static func subtitle(
        _ key: DictationSettingsViewState.Key = .fn, _ behavior: DictationSettingsViewState.KeyBehavior = .hold
    ) -> String {
        ShortcutSheet.menuSubtitle(key: key, behavior: behavior)
    }

    @Test func defaultMenuShowsEscOnCancelAndNoKeyOnStart() {
        let menu = Self.menu(Dictation(engine: .ultra), subtitle: Self.subtitle())
        #expect(menu.dictationItem.keyEquivalent == "")
        #expect(menu.cancelItem.keyEquivalent == KeyChord.escape)
        #expect(menu.cancelItem.keyEquivalentModifierMask == [])
        #expect(menu.dictationItem.subtitle == "Hold Fn\ndouble-tap to lock")
    }

    @Test func aReservedShortcutChangesTheMenuLabelAndPreservesStart() {
        let menu = Self.menu(Dictation(engine: .ultra))
        var starts = 0
        menu.actions = StatusItemController.Actions(
            start: { starts += 1 }, stop: {}, togglePause: {}, pasteLast: {}, copyLast: { false })
        let layout = StatusItemController.Layout.make(attention: false, onboardingComplete: true)
        let content = Content.make(Dictation(engine: .ultra))

        menu.chord = nil
        menu.subtitle = "VoiceOver uses\nControl and Option"
        menu.update(layout: layout, onboardingComplete: true, content: content, shortcuts: .fixed())
        #expect(menu.dictationItem.subtitle == "VoiceOver uses\nControl and Option")
        #expect(menu.dictationItem.accessibilityLabel() == "Start dictation. VoiceOver uses Control and Option.")
        menu.menu.performActionForItem(at: menu.menu.index(of: menu.dictationItem))
        #expect(starts == 1)

        menu.chord = "Control and Option"
        menu.subtitle = Self.subtitle(.controlOption)
        menu.update(layout: layout, onboardingComplete: true, content: content, shortcuts: .fixed())
        #expect(menu.dictationItem.accessibilityLabel() == "Start dictation, Control and Option")
        #expect(menu.dictationItem.subtitle == "Hold Control and Option\ndouble-tap to lock")
    }

    @Test func recordedToggleShowsOnStartAndStop() {
        var keys: [ShortcutAction: MenuKeyEquivalent] = [.toggleDictation: Self.toggle]
        let idle = Self.menu(Dictation(), shortcuts: .fixed(menuKeys: keys))
        #expect(idle.dictationItem.keyEquivalent == "d")
        #expect(idle.dictationItem.keyEquivalentModifierMask == [.control, .option])
        let listening = Self.menu(
            Dictation(state: .listening(.toggle, sessionID: Self.session)), shortcuts: .fixed(menuKeys: keys))
        // A running dictation's lead item is Insert Now (improve-notch-island D21), on the same Toggle chord.
        #expect(listening.dictationItem.title == DialCatalog.menuTitle(.insert))
        #expect(listening.dictationItem.keyEquivalent == "d")
        keys[.toggleDictation] = nil
        #expect(Self.menu(Dictation(), shortcuts: .fixed(menuKeys: keys)).dictationItem.keyEquivalent == "")
    }

    @Test func pauseShowsThePauseChord() {
        let shortcuts = ShortcutLookup.fixed(menuKeys: [.pauseDictation: Self.pause])
        let listening = Self.menu(
            Dictation(state: .listening(.handsFree, sessionID: Self.session)), shortcuts: shortcuts)
        #expect(!listening.pauseItem.isHidden)
        #expect(listening.pauseItem.keyEquivalent == " ")
        #expect(listening.pauseItem.keyEquivalentModifierMask == [.control, .shift])
        let paused = Self.menu(Dictation(state: .paused(.handsFree, sessionID: Self.session)), shortcuts: shortcuts)
        #expect(paused.pauseItem.title == "Resume Dictation")
        #expect(paused.pauseItem.keyEquivalent == " ")
    }

    @Test func keyboardShortcutsItemFollowsSettingsAndOpensTheWindow() {
        let menu = Self.menu(Dictation())
        let titles = Self.titles(menu)
        let settings = titles.firstIndex(of: "Settings…")
        #expect(settings.map { titles[$0 + 1] } == "Keyboard Shortcuts…")
        var opened = 0
        menu.openShortcuts = { opened += 1 }
        menu.menu.performActionForItem(at: menu.menu.index(of: menu.shortcutsItem))
        #expect(opened == 1)
        // Shown without dictation too: the window lists the keys whether or not a dictation runs.
        let bare = StatusItemController.Menu()
        bare.update(
            layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
            content: Content(), shortcuts: .fixed())
        #expect(!bare.shortcutsItem.isHidden)
    }

    @Test func subtitleNamesTheInstructedKey() {
        #expect(
            Self.menu(Dictation(), subtitle: Self.subtitle()).dictationItem.subtitle == "Hold Fn\ndouble-tap to lock")
        let tap = Self.menu(Dictation(), subtitle: Self.subtitle(.rightCommand, .tap))
        #expect(tap.dictationItem.subtitle == "Tap Right Command\nto start and stop")
        #expect(Self.menu(Dictation()).dictationItem.subtitle == nil)
    }

    /// No subtitle widens the menu: with every key and behavior, the menu is as wide as without a subtitle. The
    /// menu's own layout measures it, in the font AppKit draws subtitles in.
    @Test func longestSubtitlesDoNotWidenTheMenu() {
        let dictation = Dictation(transcript: Self.transcript, engine: .ultra)
        let base = Self.menu(dictation).menu.size.width
        #expect(base > 0)
        for key in DictationSettingsViewState.Key.allCases {
            for behavior in DictationSettingsViewState.KeyBehavior.allCases {
                let subtitle = Self.subtitle(key, behavior)
                let width = Self.menu(dictation, subtitle: subtitle).menu.size.width
                #expect(width <= base, "\(subtitle) widens the menu from \(base) to \(width)")
            }
        }
    }
}
