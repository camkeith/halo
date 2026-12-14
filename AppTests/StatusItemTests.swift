import AppKit
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The status item's dictation items and button (add-dictation design.md D11, D14), built from fixed values and a
/// fixed `ShortcutLookup`, so no test touches KeyboardShortcuts or the status bar.
@Suite @MainActor struct StatusItemTests {
    typealias Content = StatusItemController.Content
    typealias Dictation = StatusItemController.Dictation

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
        _ dictation: Dictation, attention: Bool = false, shortcuts: ShortcutLookup = chords
    ) -> StatusItemController.Menu {
        let menu = StatusItemController.Menu()
        menu.actions = StatusItemController.Actions(
            start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: {})
        menu.update(
            layout: .make(attention: attention, onboardingComplete: true), onboardingComplete: true,
            content: Content.make(dictation, now: now), shortcuts: shortcuts)
        menu.menu.update()
        return menu
    }

    /// The visible items' titles without Option held (alternates left out), "-" for a separator.
    static func titles(_ menu: StatusItemController.Menu) -> [String] {
        menu.menu.items.filter { !$0.isHidden && !$0.isAlternate }.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    static let tail = ["-", "Open Halo", "Settings…", "Diagnostics…", "-", "Quit Halo"]

    @Test func idle() {
        let menu = Self.menu(Dictation(speech: Self.ultraReady))
        #expect(
            Self.titles(menu)
                == [
                    "Start Dictation", "Paste Last Transcript", "Copy Last Transcript",
                    "Teach Halo the Selected Word", "Record a meeting", "Choose how Halo listens", "Hide Halo",
                    "Insert now", "Cancel dictation", "Parakeet Ultra · On this Mac",
                ] + Self.tail)
        let content = Content.make(Dictation(), now: Self.now)
        #expect(content.imageName == "halo-menubar-18")
        #expect(content.accessibilityLabel == "Halo")
    }

    @Test func listeningHandsFree() {
        let dictation = Dictation(state: .listening(.handsFree, sessionID: Self.session), speech: Self.ultraReady)
        #expect(
            Self.titles(Self.menu(dictation))
                == [
                    "Stop Dictation", "Pause Dictation", "Paste Last Transcript", "Copy Last Transcript",
                    "Teach Halo the Selected Word", "Record a meeting", "Choose how Halo listens", "Hide Halo",
                    "Insert now", "Cancel dictation", "Parakeet Ultra · On this Mac",
                ] + Self.tail)
        let content = Content.make(dictation, now: Self.now)
        #expect(content.imageName == "halo-menubar-listening-18")
        #expect(content.accessibilityLabel == "Halo, listening")
    }

    @Test func paused() {
        let dictation = Dictation(state: .paused(.toggle, sessionID: Self.session), speech: Self.ultraReady)
        #expect(Self.titles(Self.menu(dictation)).prefix(2) == ["Stop Dictation", "Resume Dictation"])
        let content = Content.make(dictation, now: Self.now)
        #expect(content.imageName == "halo-menubar-18")
        #expect(content.accessibilityLabel == "Halo, paused")
    }

    @Test func pushToTalkListeningOffersNoPause() {
        let dictation = Dictation(state: .listening(.pushToTalk, sessionID: Self.session))
        #expect(Self.titles(Self.menu(dictation)).prefix(2) == ["Stop Dictation", "Paste Last Transcript"])
        #expect(Content.make(dictation, now: Self.now).imageName == "halo-menubar-listening-18")
    }

    @Test func copiedNoticeLastsTwoMinutes() {
        let outcome = DictationOutcome.failed(.copiedInstead(.couldNotType, appName: "Notes"))
        let young = Dictation(
            lastOutcome: outcome, lastOutcomeDate: Self.now.addingTimeInterval(-119), transcript: Self.transcript)
        let menu = Self.menu(young)
        #expect(Self.titles(menu).prefix(2) == ["Start Dictation", "Copied. Press ⌘V to paste."])
        #expect(!menu.noticeItem.isEnabled)
        let old = Dictation(
            lastOutcome: outcome, lastOutcomeDate: Self.now.addingTimeInterval(-121), transcript: Self.transcript)
        #expect(Self.titles(Self.menu(old)).prefix(2) == ["Start Dictation", "Paste Last Transcript"])
    }

    @Test func keptCancelShowsItsNotice() {
        var kept = Self.transcript
        kept.cancelled = true
        let dictation = Dictation(lastOutcome: .cancelled, lastOutcomeDate: Self.now, transcript: kept)
        #expect(
            Content.make(dictation, now: Self.now).notice
                == "Cancelled. Use Paste Last Transcript to insert it anyway.")
        let plain = Dictation(lastOutcome: .cancelled, lastOutcomeDate: Self.now, transcript: nil)
        #expect(Content.make(plain, now: Self.now).notice == nil)
    }

    @Test func noticesFollowTheCopy() {
        let cases: [(DictationOutcome, String?)] = [
            (.failed(.copiedInstead(.noTextField, appName: nil)), "No text field. Copied instead."),
            (.failed(.copiedInstead(.typingOff, appName: nil)), "Copied. Press ⌘V to paste."),
            (.failed(.copiedInstead(.appNotAllowed, appName: nil)), "Copied. Press ⌘V to paste."),
            (
                .failed(.notInserted(.focusChanged, appName: "Notes")),
                "Not inserted: you switched apps. Use Paste Last Transcript."
            ),
            (
                .failed(.notInserted(.pausedTooLong, appName: nil)),
                "Paused too long, so not inserted. Use Paste Last Transcript."
            ),
            (.failed(.notInserted(.interrupted, appName: nil)), "Interrupted by sleep. Use Paste Last Transcript."),
            (.failed(.notInserted(.secureField, appName: nil)), "Not typed into a password field."),
            (
                .failed(.notInserted(.pasteboardRejected, appName: "Notes")),
                "Couldn't write to the clipboard. Use Paste Last Transcript."
            ),
            (.failed(.microphoneUnavailable), "Microphone unavailable."),
            (.failed(.noSpeechEngine), "The speech model isn't ready yet."),
            (.failed(.transcriptionFailed), "Couldn't transcribe that."),
            (.failed(.nothingHeard), nil),
            (.inserted(.verified), nil),
            (.discarded, nil),
        ]
        for (outcome, notice) in cases {
            #expect(Content.notice(outcome, keptCancel: false) == notice)
        }
        #expect(
            FloatingBarStateMap.inputKind(.failed(.notInserted(.pasteboardRejected, appName: "Notes")))
                == .failed(.pasteboardRejected))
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
            start: {}, stop: {}, togglePause: {}, pasteLast: {}, copyLast: {}, teachHalo: { taught += 1 },
            canTeach: { readable })
        let chords = ShortcutLookup.fixed(menuKeys: [
            .teachHalo: MenuKeyEquivalent(keyEquivalent: "t", modifierMask: [.control, .option])
        ])
        menu.update(
            layout: .make(attention: false, onboardingComplete: true), onboardingComplete: true,
            content: Content.make(Dictation(), now: Self.now), shortcuts: chords)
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
            copyLast: { calls.append("copy") }, pasteLastAsSpoken: { calls.append("pasteSpoken") },
            copyLastAsSpoken: { calls.append("copySpoken") })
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
        let ready = Content.make(Dictation(speech: Self.ultraReady), now: Self.now)
        #expect(ready.engineLine == "Parakeet Ultra · On this Mac")
        #expect(Content.make(Dictation(), now: Self.now).engineLine == "Speech model not ready")
        let loading = SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: [])
        #expect(Content.make(Dictation(speech: loading), now: Self.now).engineLine == "Speech model not ready")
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

    @Test func dialActionsMatchMenuLabels() {
        let menu = Self.menu(Dictation(speech: Self.ultraReady))
        let labels = [
            menu.dictationItem, menu.pauseItem, menu.pasteItem, menu.copyItem, menu.recordItem, menu.modeItem,
            menu.hideItem, menu.insertItem, menu.cancelItem,
        ].compactMap { $0.accessibilityLabel() }
        let controls = DialModel().controls + DialModel(layout: .capturing).controls
        #expect(menu.menu.item(withTitle: "Ask Halo…") == nil)
        for control in controls {
            #expect(labels.contains(control.help))
            #expect(!control.help.isEmpty)
        }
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
            let dictation = Dictation(lastOutcome: outcome, lastOutcomeDate: Self.now, keepsDictations: keep)
            #expect(
                Content.make(dictation, now: Self.now).notice
                    == (keep ? "No text field. Saved to Dictations." : "No text field. Copied instead."))
            let state = DictationState.failed(.copiedInstead(.noTextField, appName: nil))
            #expect(FloatingBarStateMap.inputKind(state, saved: keep) == .failed(.noTextField(saved: keep)))
        }
    }

    @Test func openRequestsTheSessionOrTheNewestRecovered() {
        let session = UUID()
        #expect(
            FloatingBarStateMap.openID(for: .noTextField(saved: true), lastSession: session, recoveredID: nil)
                == session.uuidString.lowercased())
        #expect(
            FloatingBarStateMap.openID(for: .noTextField(saved: false), lastSession: session, recoveredID: nil) == nil)
        #expect(
            FloatingBarStateMap.openID(for: .recovered(count: 2), lastSession: session, recoveredID: "newest")
                == "newest")
        #expect(FloatingBarStateMap.openID(for: .microphoneUnavailable, lastSession: session, recoveredID: "x") == nil)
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

    @Test func recoveredDictationsIsHiddenByDefault() {
        let menu = Self.menu(Dictation(speech: Self.ultraReady))
        #expect(menu.recoveredItem.isHidden)
        #expect(!Self.titles(menu).contains("Recovered Dictations"))
    }

    @Test func recoveredDictationsOpensTheNewestRecoveredItem() async {
        let history = DictationHistory(settings: temporaryHistorySettings(), stopPlayback: {})
        let recovery = DictationRecovery(
            store: OneRecovered(), retry: DictationRetry(speech: ScriptedSpeech([]).transcriber, status: { nil }),
            history: history, settings: temporaryHistorySettings())
        await recovery.run()
        #expect(recovery.hasUnseenRecovered)
        let menu = Self.menu(
            Dictation(
                speech: Self.ultraReady,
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

    @Test func choosingDictationsInTheSidebarClearsTheFlag() async {
        let history = DictationHistory(settings: temporaryHistorySettings(), stopPlayback: {})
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
}
