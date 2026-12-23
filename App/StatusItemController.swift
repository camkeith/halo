import AppKit
import HaloCore
import HaloPlatform
import HaloUI

/// The menu bar item (design.md D4, add-dictation D11). The button shows the template Halo image, and the image with
/// the capture dot while a dictation listens. Until onboarding is complete "Finish Setting Up Halo…" takes Open
/// Halo's place, because onboarding replaces the main window (D12); after it, "Halo Needs Attention" leads while a
/// check needs the user and stands in for Diagnostics…, which it opens, so Open Halo stays
/// (add-permissions-onboarding D11). The dictation items follow the lead: Start Dictation or Insert Now, Pause or
/// Resume, Cancel Dictation, the last outcome's notice, Paste and Copy Last Transcript with their recorded chords and
/// their Option alternates that use the words as spoken (add-dictation-cleanup D9), Undo AI Edit, then the notch's
/// tools with the same titles as the dial (improve-notch-island D21): Open Dictations, Microphone, Language, Clean Up
/// Dictation, Listening Mode, Show Halo Controls, Hide While Presenting and Hide Halo, and the engine line. While a
/// meeting is open the menu leads with a disabled "Recording 0:12:04" or "Paused 0:12:04" line, and the button carries
/// the capture dot while it records (add-meeting-capture D18).
final class StatusItemController: NSObject, NSMenuDelegate {
    /// Which items the menu shows, above the separator and Quit Halo.
    struct Layout: Equatable {
        /// "Finish Setting Up Halo…" or "Halo Needs Attention", nil when neither applies.
        var lead: String?
        var showsOpenHalo: Bool
        var showsDiagnostics: Bool

        static func make(attention: Bool, onboardingComplete: Bool) -> Layout {
            if !onboardingComplete {
                return Layout(lead: "Finish Setting Up Halo…", showsOpenHalo: false, showsDiagnostics: true)
            }
            if attention { return Layout(lead: "Halo Needs Attention", showsOpenHalo: true, showsDiagnostics: false) }
            return Layout(lead: nil, showsOpenHalo: true, showsDiagnostics: true)
        }
    }

    /// The dictation facts the status item shows (D11), as values.
    struct Dictation: Equatable {
        var state: DictationState = .idle
        /// The capture is a voice command (add-voice-commands D14).
        var isCommand = false
        var transcript: LastTranscript?
        /// The engine a dictation starting now gets (`SpeechRoute.engine`); nil while none can serve.
        var engine: SpeechEngineID?
        /// The newest recovered dictation while the recovered flag is set (add-dictation-history D4); nil hides
        /// "Recovered Dictations".
        var recoveredID: String?
    }

    /// The meeting facts the status item shows (add-meeting-capture D18), as values.
    struct Meeting: Equatable {
        var activity: MeetingActivity = .idle
        var elapsedMilliseconds = 0
        /// The call the menu offers to record ("Record Zoom call") while it lasts, and its process.
        var offerAppName: String?
        var offerPID: Int32?
        /// The live captions card is switched on (add-notch-meetings D13).
        var captionsOn = false
    }

    /// What the button and the dictation items show, from `Dictation` (D11, D14) and `Meeting`.
    struct Content: Equatable {
        static let plainImage = "halo-menubar-18"
        static let listeningImage = "halo-menubar-listening-18"

        var imageName = plainImage
        var accessibilityLabel = "Halo"
        /// A session listens or is paused: the first dictation item inserts it.
        var sessionActive = false
        /// A session listens, is paused or is writing: Cancel Dictation shows (while writing it keeps the words for
        /// Paste Last, as the dial's Don't insert does).
        var cancellable = false
        /// "Start Dictation" or "Insert Now" (D21: the dial's `start` and `insert` titles).
        var dictationTitle: String {
            DialCatalog.menuTitle(sessionActive ? .insert : .start) ?? "Start Dictation"
        }
        /// "Pause Dictation" or "Resume Dictation" for a locked session; nil hides the item.
        var pauseTitle: String?
        /// Paste and Copy Last Transcript are enabled.
        var hasTranscript = false
        var engineLine = "Speech model not ready"
        /// The dictation "Recovered Dictations" selects; nil hides the item.
        var recoveredID: String?
        /// "Recording 0:12:04" or "Paused 0:12:04" while a meeting is open; nil hides the line.
        var meetingHeader: String?
        /// The meeting's timer beside the mark while a meeting is open (#195): the item's own recording indicator,
        /// which a dictation, a notice or Hide While Presenting never replaces. Dictation alone shows no text.
        var meetingTimer: String?
        /// Meetings can start: the library is open, so the coordinator exists.
        var meetingsAvailable = false
        /// A meeting records or is paused: the record item stops it, and Pause and Open Meeting show.
        var meetingOpen = false
        /// The dial's Record Meeting and Stop recording share these words (add-notch-meetings D8).
        var recordTitle: String {
            DialCatalog.menuTitle(.recordMeeting, meetingOpen: meetingOpen) ?? "Record Meeting"
        }
        /// "Pause Meeting" or "Resume Meeting"; nil hides the item.
        var meetingPauseTitle: String?
        /// The meeting is paused: the item reads Resume Meeting and only resumes.
        var meetingPaused = false
        /// The live captions card is switched on, so the item reads Hide Live Captions (add-notch-meetings D13).
        var captionsOn = false
        /// "Record Zoom call" while a call is offered and no meeting is open; nil hides the item.
        var offerTitle: String? { offerAppName.map { DialCatalog.recordOfferTitle(appName: $0) } }
        /// The offered call the item names, so its click records only that call (add-notch-meetings D9).
        var offerAppName: String?
        var offerPID: Int32?

        /// `meeting` is nil while meetings are unavailable (the library is not open): no meeting item shows.
        static func make(_ dictation: Dictation, meeting: Meeting? = nil) -> Content {
            var content = Content()
            if let meeting {
                content.meetingsAvailable = true
                content.applyMeeting(meeting)
            }
            let meetingLabel = content.accessibilityLabel
            switch dictation.state {
            case .listening(let mode, _):
                content.imageName = listeningImage
                content.accessibilityLabel = dictation.isCommand ? "Halo, listening for a command" : "Halo, listening"
                content.sessionActive = true
                content.cancellable = true
                if mode != .pushToTalk { content.pauseTitle = DialCatalog.menuTitle(.pause) }
            case .paused:
                content.accessibilityLabel = "Halo, paused"
                content.sessionActive = true
                content.cancellable = true
                content.pauseTitle = DialCatalog.menuTitle(.pause, paused: true)
            case .finalizing:
                content.cancellable = true
            case .idle, .inserted, .failed: break
            }

            content.hasTranscript = dictation.transcript != nil
            content.recoveredID = dictation.recoveredID
            if let engine = dictation.engine {
                content.engineLine = "\(engine.displayName) · On this Mac"
            }
            // A dictation's label leads; the open meeting stays named after it ("Halo, listening, recording a
            // meeting").
            if content.meetingOpen, content.accessibilityLabel != meetingLabel {
                content.accessibilityLabel += meetingLabel.replacingOccurrences(of: "Halo", with: "")
            }
            return content
        }

        /// The meeting's header, items and capture dot; a dictation's own button state, set after this, wins.
        private mutating func applyMeeting(_ meeting: Meeting) {
            captionsOn = meeting.captionsOn
            let timer = TimerFormat.meeting(meeting.elapsedMilliseconds / 1_000)
            switch meeting.activity {
            case .recording:
                meetingHeader = "Recording \(timer)"
                meetingTimer = timer
                meetingOpen = true
                meetingPauseTitle = DialCatalog.menuTitle(.pauseMeeting)
                imageName = Self.listeningImage
                accessibilityLabel = "Halo, recording a meeting"
            case .paused:
                meetingHeader = "Paused \(timer)"
                meetingTimer = timer
                meetingOpen = true
                meetingPauseTitle = DialCatalog.menuTitle(.pauseMeeting, paused: true)
                meetingPaused = true
                accessibilityLabel = "Halo, meeting paused"
            case .idle, .processing:
                offerAppName = meeting.offerAppName
                offerPID = meeting.offerPID
            }
        }
    }

    /// The dictation commands the menu sends; nil when no dictation runs (a test host).
    struct Actions {
        var start: () -> Void
        var stop: () -> Void
        var togglePause: () -> Void
        var pasteLast: () -> Void
        var copyLast: () -> Bool
        /// The Option alternates: the raw words, before cleanup (`LastTranscript.rawText`).
        var pasteLastAsSpoken: () -> Void = {}
        var copyLastAsSpoken: () -> Bool = { false }
        var insertNow: () -> Void = {}
        var cancelDictation: () -> Void = {}
        /// Teach Halo the selected word (add-personalization D13), and whether there is an app to read it from.
        var teachHalo: () -> Void = {}
        var canTeach: () -> Bool = { false }
        var openMeeting: () -> Void = {}
        /// The one-way meeting commands of the dial and this menu (add-notch-meetings D8, D9): each is a no-op in
        /// the wrong state, so a second click, a stale Return or a menu item drawn before the state changed never
        /// undoes the first. `recordOfferedCall` records only while that process (or, without one, that app) is
        /// still the call offered.
        var startMeeting: () -> Void = {}
        /// False when no meeting is live to stop (the moment after a sleep stop, while the dial still shows Stop), so
        /// the dial stays open rather than close without acting.
        var stopMeeting: () -> Bool = { false }
        var pauseMeeting: () -> Void = {}
        var resumeMeeting: () -> Void = {}
        var recordOfferedCall: (_ pid: Int32?, _ appName: String) -> Void = { _, _ in }
        /// Shows or hides the live captions card (add-notch-meetings D13).
        var showCaptions: (Bool) -> Void = { _ in }
        /// Marks this moment of the recording (add-notch-meetings D14); a no-op while nothing records.
        var markMoment: () -> Void = {}
    }

    /// The notch's tools the status menu shares with the dial and More (improve-notch-island D21), read when the
    /// menu opens; nil until the dictation pipeline exists.
    struct Tools {
        var microphone: @MainActor () -> NSMenu
        var language: @MainActor () -> NSMenu
        var listeningMode: @MainActor () -> NSMenu
        var cleanUp: @MainActor () -> Bool
        var toggleCleanUp: @MainActor () -> Void
        var aiEdit: @MainActor () -> NotchTools.AIEditCommand?
        var toggleAIEdit: @MainActor (NotchTools.AIEditCommand) -> Void
        var openDictations: @MainActor () -> Void
        /// The notch is the surface and may draw its controls.
        var showControlsAvailable: @MainActor () -> Bool
        var showControls: @MainActor () -> Void
        var hideState: @MainActor () -> CaptureHideState
        var setHideState: @MainActor (CaptureHideState) -> Void
    }

    /// The menu itself, apart from the status bar so tests can build it (D11 order).
    final class Menu: NSObject, NSMenuItemValidation {
        let menu = NSMenu()
        let leadItem = NSMenuItem(title: "", action: #selector(openLead), keyEquivalent: "")
        let recoveredItem = NSMenuItem(
            title: "Recovered Dictations", action: #selector(openRecoveredDictations), keyEquivalent: "")
        let dictationItem = NSMenuItem(title: "", action: #selector(startOrStop), keyEquivalent: "")
        let pauseItem = NSMenuItem(title: "", action: #selector(togglePause), keyEquivalent: "")
        let noticeItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        private let noticeActionItem = NSMenuItem(title: "", action: #selector(actOnNotice(_:)), keyEquivalent: "")
        let pasteItem = NSMenuItem(title: "Paste Last Transcript", action: #selector(pasteLast), keyEquivalent: "")
        let copyItem = NSMenuItem(title: "Copy Last Transcript", action: #selector(copyLast), keyEquivalent: "")
        let teachItem = NSMenuItem(
            title: HaloEdition.isAppStore ? "Teach Halo the Copied Word" : "Teach Halo the Selected Word",
            action: #selector(teachHalo), keyEquivalent: "")
        /// Shown in place of its primary while Option is held (add-dictation-cleanup D9).
        let pasteSpokenItem = NSMenuItem(
            title: "Paste Last Transcript as Spoken", action: #selector(pasteLastAsSpoken), keyEquivalent: "")
        let copySpokenItem = NSMenuItem(
            title: "Copy Last Transcript as Spoken", action: #selector(copyLastAsSpoken), keyEquivalent: "")
        let cancelItem = NSMenuItem(
            title: DialCatalog.menuTitle(.cancel)!, action: #selector(cancelDictation), keyEquivalent: "")
        private(set) var aiEditItem = NSMenuItem(title: "", action: #selector(toggleAIEdit(_:)), keyEquivalent: "")
        let dictationsItem = NSMenuItem(
            title: DialCatalog.menuTitle(.dictations)!, action: #selector(openDictations), keyEquivalent: "")
        let microphoneItem = NSMenuItem(title: DialCatalog.menuTitle(.microphone)!, action: nil, keyEquivalent: "")
        let languageItem = NSMenuItem(title: DictationSettingsViewState.languageTitle, action: nil, keyEquivalent: "")
        let cleanUpItem = NSMenuItem(
            title: NotchTools.cleanUpTitle, action: #selector(toggleCleanUp), keyEquivalent: "")
        let listeningItem = NSMenuItem(title: "Listening Mode", action: nil, keyEquivalent: "")
        let controlsItem = NSMenuItem(
            title: ShortcutAction.showHaloControls.title, action: #selector(showControls), keyEquivalent: "")
        let presentingItem = NSMenuItem(
            title: NotchTools.presentingTitle, action: #selector(togglePresenting), keyEquivalent: "")
        /// Hide Halo ▸ (For 1 Hour, Until Halo Relaunches); "Show Halo" while Halo is hidden.
        let hideItem = NSMenuItem(title: "Hide Halo", action: nil, keyEquivalent: "")
        let engineItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let openItem = NSMenuItem(title: "Open Halo", action: #selector(openMain), keyEquivalent: "")
        /// Today's note (add-notes-editor D16); shown once Notes ship.
        let todayItem = NSMenuItem(title: "Open Today", action: #selector(openTodayNote), keyEquivalent: "")
        /// Nil-targeted, like Halo › Settings…, so the app delegate opens the Settings window.
        let settingsItem = NSMenuItem(
            title: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: "")
        let diagnosticsItem = NSMenuItem(title: "Diagnostics…", action: #selector(showDiagnostics), keyEquivalent: "")
        /// Opens the Keyboard Shortcuts window (add-onboarding-shortcuts D13).
        let shortcutsItem = NSMenuItem(
            title: "Keyboard Shortcuts…", action: #selector(showShortcuts), keyEquivalent: "")
        /// Disabled text in Martian Mono: no action.
        let meetingHeaderItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let offerItem = NSMenuItem(title: "", action: #selector(recordOffer(_:)), keyEquivalent: "")
        let recordItem = NSMenuItem(title: "Record Meeting", action: #selector(recordMeeting(_:)), keyEquivalent: "")
        let meetingPauseItem = NSMenuItem(title: "", action: #selector(pauseOrResumeMeeting(_:)), keyEquivalent: "")
        let openMeetingItem = NSMenuItem(
            title: DialCatalog.menuTitle(.openMeeting) ?? "Open Meeting", action: #selector(openMeeting(_:)),
            keyEquivalent: "")
        /// Only while the meeting records: a paused one has no moment to mark (add-notch-meetings D14).
        let markItem = NSMenuItem(
            title: DialCatalog.menuTitle(.markMoment) ?? "Mark Moment", action: #selector(markMoment(_:)),
            keyEquivalent: "")
        let captionsItem = NSMenuItem(title: "", action: #selector(showCaptions(_:)), keyEquivalent: "")

        var actions: Actions?
        /// The notch's tools (D21); nil hides their rows.
        var tools: Tools?
        /// The dictation key's name, used for the Start dictation accessibility label.
        var chord: String? = "Fn"
        /// How to start dictating with the instructed key, under Start or Stop Dictation, from the shortcut sheet
        /// (add-onboarding-shortcuts D13); nil shows none.
        var subtitle: String?
        var openWindow: () -> Void = {}
        var openOnboarding: () -> Void = {}
        var openDiagnostics: () -> Void = {}
        /// Ask's rows (add-ask D7, quick-ask spec): Ask Halo… (with ⌃⌘K only while registered), Continue: {title}
        /// while Quick Ask holds a hidden chat, and the running row once chats have been writing or waiting for 30 s.
        struct AskActions {
            var summon: () -> Void
            var continueChat: () -> (id: String, title: String)?
            var openChat: (String) -> Void
            var openAsk: () -> Void
        }

        private var askActions: AskActions?
        private(set) var quickAskItem: NSMenuItem?
        let continueItem = NSMenuItem(title: "", action: #selector(continueQuickAsk), keyEquivalent: "")
        let askRunningItem = NSMenuItem(title: "", action: #selector(openAsk), keyEquivalent: "")
        private var quickAskShortcut: QuickAskShortcut?
        private var quickAskLookup = ShortcutLookup.fixed()
        private var continueID: String?
        private var askActivity: [String: AskRunner.Activity] = [:]
        /// When chats started writing or waiting without a break; the running row waits 30 s from here.
        private(set) var askBusySince: Date?
        static let askRunningDelay: TimeInterval = 30

        func installQuickAsk(shortcut: QuickAskShortcut?, lookup: ShortcutLookup, actions: AskActions) {
            guard askActions == nil else { return }
            askActions = actions
            quickAskShortcut = shortcut
            quickAskLookup = lookup
            let item = NSMenuItem(title: "Ask Halo…", action: #selector(showQuickAsk), keyEquivalent: "")
            item.target = self
            quickAskItem = item
            continueItem.target = self
            askRunningItem.target = self
            continueItem.isHidden = true
            askRunningItem.isHidden = true
            let index = menu.index(of: openItem) + 1
            menu.insertItem(item, at: index)
            menu.insertItem(continueItem, at: index + 1)
            menu.insertItem(askRunningItem, at: index + 2)
            refreshQuickAskChord()
        }

        func refreshQuickAskChord() {
            guard let quickAskItem else { return }
            let key = quickAskShortcut?.isRegistered == true ? quickAskLookup.menuKey(.quickAsk) : nil
            DictationShortcuts.apply(key, to: quickAskItem)
        }

        /// The runner's activity; the running row's 30 s clock starts when the first chat starts work.
        func setAskActivity(_ activity: [String: AskRunner.Activity], now: Date = Date()) {
            askActivity = activity
            if activity.isEmpty {
                askBusySince = nil
            } else if askBusySince == nil {
                askBusySince = now
            }
            refreshAskRows(now: now)
        }

        /// Refreshes Continue and the running row; the menu calls it as it opens.
        func refreshAskRows(now: Date = Date()) {
            guard let askActions else { return }
            let chat = askActions.continueChat()
            continueID = chat?.id
            continueItem.title = chat.map { "Continue: \($0.title)" } ?? ""
            continueItem.isHidden = chat == nil
            let title = askBusySince.flatMap { since in
                now.timeIntervalSince(since) >= Self.askRunningDelay ? Self.askRunningTitle(askActivity) : nil
            }
            askRunningItem.title = title ?? ""
            askRunningItem.isHidden = title == nil
        }

        /// "Writing in 2 chats", "1 chat waiting", or "Writing in 1 chat, 2 waiting"; nil with nothing running.
        static func askRunningTitle(_ activity: [String: AskRunner.Activity]) -> String? {
            let writing = activity.values.filter { if case .writing = $0 { true } else { false } }.count
            let waiting = activity.count - writing
            func chats(_ count: Int) -> String { count == 1 ? "1 chat" : "\(count) chats" }
            switch (writing, waiting) {
            case (0, 0): return nil
            case (0, _): return "\(chats(waiting)) waiting"
            case (_, 0): return "Writing in \(chats(writing))"
            default: return "Writing in \(chats(writing)), \(waiting) waiting"
            }
        }

        @objc private func showQuickAsk() { askActions?.summon() }

        @objc private func continueQuickAsk() {
            guard let continueID else { return }
            askActions?.openChat(continueID)
        }

        @objc private func openAsk() { askActions?.openAsk() }

        var openShortcuts: () -> Void = {}
        /// Opens the main window on Dictations with the given dictation selected.
        var openRecovered: (String) -> Void = { _ in }
        /// Opens today's note; nil hides Open Today (Notes do not ship, or the library is not open yet).
        var openToday: (() -> Void)? {
            didSet { todayItem.isHidden = openToday == nil }
        }
        private weak var noticeCenter: NoticeCenter?
        private var menuNotice: HaloNotice?
        private var noticeFallback: StatusItemPlacement.Fallback?
        private var onboardingComplete = true
        private var content = Content()
        /// The meeting items as the menu drew them when it opened: while the menu is open an update changes the
        /// header's timer, never what a meeting item says or does, so an auto-stop cannot turn the Stop under the
        /// pointer into Record (add-notch-meetings D8). Caught up when the menu closes.
        private var meetingItems = Content()
        /// The menu is open (`menuWillOpen` to `menuDidClose`).
        var isOpen = false

        /// What a meeting item named when it was drawn, kept on the item (`representedObject`): the item acts on it,
        /// never on the live state, so More's copies of these rows (`NotchTools.appendStatusMenu`) act as their titles
        /// say too (add-notch-meetings D8, D9).
        enum MeetingIntent: Equatable {
            case record, stop, pause, resume, open
            case captions(show: Bool)
            case mark
            case offer(pid: Int32?, appName: String)
        }
        /// The two separators around the notch's tools, hidden with them.
        private let toolsSeparator = NSMenuItem.separator()
        private let haloSeparator = NSMenuItem.separator()
        /// Keeps the Hide Halo submenu's target alive.
        private let hideMenu = NSMenu(title: "Hide Halo")

        override init() {
            super.init()
            noticeItem.isHidden = true
            noticeActionItem.isHidden = true
            aiEditItem.isHidden = true
            let dictationItems = [
                dictationItem, pauseItem, cancelItem, noticeItem, noticeActionItem, pasteItem, pasteSpokenItem,
                copyItem, copySpokenItem, teachItem, aiEditItem, offerItem, recordItem, meetingPauseItem,
                openMeetingItem, markItem, captionsItem,
            ]
            let toolItems = [
                toolsSeparator, dictationsItem, microphoneItem, languageItem, cleanUpItem, listeningItem,
                haloSeparator, controlsItem, presentingItem, hideItem, engineItem,
            ]
            teachItem.toolTip =
                HaloEdition.isAppStore ? "Copy the word first." : "In apps Halo can't read, copy the word first."
            for item in [pasteSpokenItem, copySpokenItem] {
                item.isAlternate = true
                item.keyEquivalentModifierMask = .option
                item.setAccessibilityLabel(item.title)
            }
            cancelItem.setAccessibilityLabel(cancelItem.title)
            meetingHeaderItem.isEnabled = false
            // Esc cancels a dictation wherever the user is (add-onboarding-shortcuts D13).
            cancelItem.keyEquivalent = KeyChord.escape
            cancelItem.keyEquivalentModifierMask = []
            pasteItem.setAccessibilityLabel("Paste last dictation again")
            copyItem.setAccessibilityLabel("Copy last dictation")
            todayItem.isHidden = true
            hideMenu.autoenablesItems = false
            for (title, state) in [
                ("For 1 Hour", CaptureHideState.hiddenForOneHour), ("Until Halo Relaunches", .hiddenUntilNextLaunch),
            ] {
                let item = NSMenuItem(title: title, action: #selector(hide(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = state == .hiddenForOneHour ? "hour" : "relaunch"
                hideMenu.addItem(item)
            }
            let targeted =
                [leadItem, recoveredItem] + dictationItems + toolItems
                + [openItem, todayItem, shortcutsItem, diagnosticsItem]
            for item in targeted
            where item.action != nil {
                item.target = self
            }
            for item in [meetingHeaderItem, leadItem, recoveredItem] + dictationItems + toolItems { menu.addItem(item) }
            menu.addItem(.separator())
            for item in [openItem, todayItem, settingsItem, shortcutsItem, diagnosticsItem] { menu.addItem(item) }
            menu.addItem(.separator())
            menu.addItem(
                NSMenuItem(title: "Quit Halo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        }

        /// Shows the layout, the dictation content, the instructed key's subtitle and the recorded chords of Start or
        /// Stop (Toggle), Pause, Paste Last and Copy Last.
        func update(layout: Layout, onboardingComplete: Bool, content: Content, shortcuts: ShortcutLookup) {
            self.onboardingComplete = onboardingComplete
            self.content = content
            if !isOpen { meetingItems = content }
            leadItem.title = layout.lead ?? ""
            leadItem.isHidden = layout.lead == nil
            recoveredItem.isHidden = content.recoveredID == nil
            openItem.isHidden = !layout.showsOpenHalo
            diagnosticsItem.isHidden = !layout.showsDiagnostics
            let dictation = actions != nil
            dictationItem.title = content.dictationTitle
            dictationItem.subtitle = subtitle
            dictationItem.isHidden = !dictation
            pauseItem.title = content.pauseTitle ?? ""
            pauseItem.isHidden = !dictation || content.pauseTitle == nil
            cancelItem.isHidden = !dictation || !content.cancellable

            for item in [pasteItem, pasteSpokenItem, copyItem, copySpokenItem, teachItem] { item.isHidden = !dictation }
            let startLabel =
                chord.map { "Start dictation, \($0)" }
                ?? "Start dictation. VoiceOver uses Control and Option."
            dictationItem.setAccessibilityLabel(content.sessionActive ? content.dictationTitle : startLabel)
            pauseItem.setAccessibilityLabel(
                content.pauseTitle == DialCatalog.menuTitle(.pause, paused: true)
                    ? "Resume dictation" : "Pause dictation")
            DictationShortcuts.apply(shortcuts.menuKey(.toggleDictation), to: dictationItem)
            DictationShortcuts.apply(shortcuts.menuKey(.pauseDictation), to: pauseItem)
            DictationShortcuts.apply(shortcuts.menuKey(.pasteLastTranscript), to: pasteItem)
            DictationShortcuts.apply(shortcuts.menuKey(.copyLastTranscript), to: copyItem)
            DictationShortcuts.apply(shortcuts.menuKey(.teachHalo), to: teachItem)
            DictationShortcuts.apply(shortcuts.menuKey(.openToday), to: todayItem)
            DictationShortcuts.apply(shortcuts.menuKey(.undoAIEdit), to: aiEditItem)
            DictationShortcuts.apply(shortcuts.menuKey(.openDictations), to: dictationsItem)
            DictationShortcuts.apply(shortcuts.menuKey(.showHaloControls), to: controlsItem)
            DictationShortcuts.apply(shortcuts.menuKey(.hideWhilePresenting), to: presentingItem)
            for (alternate, primary) in [(pasteSpokenItem, pasteItem), (copySpokenItem, copyItem)] {
                alternate.keyEquivalent = primary.keyEquivalent
                alternate.keyEquivalentModifierMask = Self.alternateMask(primary.keyEquivalentModifierMask)
            }
            engineItem.title = content.engineLine
            engineItem.isHidden = !dictation
            updateMeeting(content, items: meetingItems, available: dictation, shortcuts: shortcuts)
            refreshTools()
        }

        /// The meeting header in Martian Mono from `content`; the record item with its chord, Pause or Resume, Open,
        /// Mark Moment, the captions and the offer from `items`, as the open menu drew them.
        private func updateMeeting(_ content: Content, items: Content, available: Bool, shortcuts: ShortcutLookup) {
            meetingHeaderItem.isHidden = content.meetingHeader == nil
            if let header = content.meetingHeader {
                meetingHeaderItem.title = header
                meetingHeaderItem.attributedTitle = Self.headerTitle(header)
            }
            recordItem.isHidden = !available || !items.meetingsAvailable
            recordItem.title = items.recordTitle
            recordItem.representedObject = items.meetingOpen ? MeetingIntent.stop : MeetingIntent.record
            recordItem.setAccessibilityLabel(items.meetingOpen ? "Stop recording meeting" : "Record a meeting")
            DictationShortcuts.apply(shortcuts.menuKey(.recordMeeting), to: recordItem)
            meetingPauseItem.title = items.meetingPauseTitle ?? ""
            meetingPauseItem.isHidden = !available || items.meetingPauseTitle == nil
            meetingPauseItem.representedObject =
                items.meetingOpen ? (items.meetingPaused ? MeetingIntent.resume : MeetingIntent.pause) : nil
            openMeetingItem.isHidden = !available || !items.meetingOpen
            openMeetingItem.representedObject = items.meetingOpen ? MeetingIntent.open : nil
            let marks = items.meetingOpen && !items.meetingPaused
            markItem.isHidden = !available || !marks
            markItem.representedObject = marks ? MeetingIntent.mark : nil
            DictationShortcuts.apply(shortcuts.menuKey(.markMoment), to: markItem)
            captionsItem.title = DialCatalog.menuTitle(.captions, captionsOn: items.captionsOn) ?? ""
            captionsItem.isHidden = !available || !items.meetingOpen
            captionsItem.representedObject =
                items.meetingOpen ? MeetingIntent.captions(show: !items.captionsOn) : nil
            offerItem.title = items.offerTitle ?? ""
            offerItem.isHidden = !available || items.offerTitle == nil
            offerItem.representedObject = items.offerAppName.map {
                MeetingIntent.offer(pid: items.offerPID, appName: $0)
            }
        }

        /// "Recording" in the menu font and the timer in Martian Mono, both in the disabled color.
        private static func headerTitle(_ header: String) -> NSAttributedString {
            let font = NSFont.menuFont(ofSize: 0)
            let color = NSColor.disabledControlTextColor
            let title = NSMutableAttributedString(
                string: header, attributes: [.font: font, .foregroundColor: color])
            if let space = header.firstIndex(of: " ") {
                let timer = NSRange(header.index(after: space)..., in: header)
                title.addAttribute(
                    .font, value: HaloFonts.nsFont(HaloTokens.Typography.monoTimer, size: font.pointSize), range: timer)
            }
            return title
        }

        func setNoticeLine(_ notice: HaloNotice?, center: NoticeCenter) {
            noticeCenter = center
            let fallback = notice.flatMap { center.homeFallback(for: $0) }
            let hideStatusLine = notice == nil
            guard menuNotice != notice || noticeFallback != fallback || noticeItem.isHidden != hideStatusLine
            else { return }
            menuNotice = notice
            noticeFallback = fallback
            noticeItem.title = notice.map(NoticeMapping.line) ?? ""
            noticeItem.isHidden = hideStatusLine
            noticeItem.action = fallback == nil ? nil : #selector(openNoticeHome(_:))
            noticeItem.target = fallback == nil ? nil : self
            noticeItem.isEnabled = fallback != nil
            noticeItem.representedObject = notice
            noticeActionItem.title = notice?.action?.verb ?? ""
            noticeActionItem.isHidden = notice?.action == nil
            noticeActionItem.representedObject = notice
        }

        /// The notch's rows from `tools` (D21): submenus are built only when the menu opens (`withSubmenus`), so no
        /// device list is read on a dictation state change.
        func refreshTools(withSubmenus: Bool = false) {
            let tools = actions == nil ? nil : self.tools
            if withSubmenus { prepareAIEditItem(tools?.aiEdit()) }
            let toolItems = [
                toolsSeparator, dictationsItem, microphoneItem, languageItem, cleanUpItem, listeningItem,
                haloSeparator, controlsItem, presentingItem, hideItem,
            ]
            guard let tools else {
                for item in toolItems + [aiEditItem] { item.isHidden = true }
                return
            }
            for item in toolItems { item.isHidden = false }

            cleanUpItem.state = tools.cleanUp() ? .on : .off
            controlsItem.isHidden = !tools.showControlsAvailable()
            let hide = tools.hideState()
            presentingItem.state = hide == .hiddenWhilePresenting ? .on : .off
            let hidden = hide == .hiddenForOneHour || hide == .hiddenUntilNextLaunch
            hideItem.title = hidden ? "Show Halo" : "Hide Halo"
            hideItem.action = hidden ? #selector(showHalo) : nil
            hideItem.target = hidden ? self : nil
            let submenu = hidden ? nil : hideMenu
            if hideItem.submenu !== submenu { hideItem.submenu = submenu }
            guard withSubmenus else { return }
            microphoneItem.submenu = tools.microphone()
            languageItem.submenu = tools.language()
            listeningItem.submenu = tools.listeningMode()
        }

        /// Replace the row only at menu preparation. A retained sender keeps its original command, even if
        /// another opening has already prepared its replacement.
        private func prepareAIEditItem(_ command: NotchTools.AIEditCommand?) {
            let row = NSMenuItem(
                title: command?.title ?? "", action: #selector(toggleAIEdit(_:)),
                keyEquivalent: aiEditItem.keyEquivalent)
            row.keyEquivalentModifierMask = aiEditItem.keyEquivalentModifierMask
            row.target = self
            row.representedObject = command
            row.isHidden = command == nil
            if let command { row.toolTip = DialCatalog.aiEditConfirmation(undone: !command.undone) }
            let index = menu.index(of: aiEditItem)
            menu.removeItem(at: index)
            menu.insertItem(row, at: index)
            aiEditItem = row
        }

        /// An alternate shares its primary's key and adds Option, so AppKit pairs them. AppKit folds the pair only
        /// when the masks differ, so a chord that already holds Option adds the first modifier it lacks instead.
        static func alternateMask(_ primary: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
            let extra = [NSEvent.ModifierFlags.option, .shift, .control, .command].first { !primary.contains($0) }
            return primary.union(extra ?? .option)
        }

        /// More builds its own transcript rows rather than duplicating the status menu's.
        static func isMoreTranscriptRow(_ item: NSMenuItem) -> Bool {
            switch item.action {
            case #selector(pasteLastAsSpoken), #selector(copyLastAsSpoken), #selector(toggleAIEdit(_:)): true
            default: false
            }
        }

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            switch menuItem {
            case pasteItem, copyItem, pasteSpokenItem, copySpokenItem: content.hasTranscript && actions != nil
            case dictationItem, pauseItem, cancelItem: actions != nil
            case todayItem: openToday != nil
            case teachItem: actions?.canTeach() ?? false
            case meetingHeaderItem: false
            default: true
            }
        }

        /// A buried status item's attention home is the main window. Onboarding still takes precedence.
        @objc private func openLead() {
            if !onboardingComplete {
                openOnboarding()
            } else if noticeCenter?.statusItemHidden == true {
                openWindow()
            } else {
                openDiagnostics()
            }
        }

        @objc private func openNoticeHome(_ item: NSMenuItem) {
            guard let notice = item.representedObject as? HaloNotice else { return }
            noticeCenter?.actOnMenuLine(notice, openHome: true)
        }

        @objc private func actOnNotice(_ item: NSMenuItem) {
            guard let notice = item.representedObject as? HaloNotice else { return }
            noticeCenter?.actOnMenuLine(notice, openHome: false)
        }

        @objc private func startOrStop() { content.sessionActive ? actions?.insertNow() : actions?.start() }

        @objc private func togglePause() { actions?.togglePause() }
        @objc private func pasteLast() { actions?.pasteLast() }
        @objc private func copyLast() { _ = actions?.copyLast() }
        @objc private func teachHalo() { actions?.teachHalo() }
        @objc private func pasteLastAsSpoken() { actions?.pasteLastAsSpoken() }
        @objc private func copyLastAsSpoken() { _ = actions?.copyLastAsSpoken() }
        @objc private func cancelDictation() { actions?.cancelDictation() }
        // The meeting items act on the intent drawn on the clicked item, a copy in More included (add-notch-meetings
        // D8): Stop Recording Meeting never starts one, Pause Meeting never resumes, Open Meeting needs an open
        // meeting, and Record Zoom call records only that call.
        @objc private func recordMeeting(_ item: NSMenuItem) {
            switch item.representedObject as? MeetingIntent {
            case .stop?: _ = actions?.stopMeeting()
            case .record?: actions?.startMeeting()
            default: break
            }
        }
        @objc private func pauseOrResumeMeeting(_ item: NSMenuItem) {
            switch item.representedObject as? MeetingIntent {
            case .pause?: actions?.pauseMeeting()
            case .resume?: actions?.resumeMeeting()
            default: break
            }
        }
        @objc private func openMeeting(_ item: NSMenuItem) {
            guard item.representedObject as? MeetingIntent == .open else { return }
            actions?.openMeeting()
        }
        @objc private func markMoment(_ item: NSMenuItem) {
            guard item.representedObject as? MeetingIntent == .mark else { return }
            actions?.markMoment()
        }
        @objc private func showCaptions(_ item: NSMenuItem) {
            guard case .captions(let show)? = item.representedObject as? MeetingIntent else { return }
            actions?.showCaptions(show)
        }
        @objc private func recordOffer(_ item: NSMenuItem) {
            guard case .offer(let pid, let appName)? = item.representedObject as? MeetingIntent else { return }
            actions?.recordOfferedCall(pid, appName)
        }
        @objc private func toggleAIEdit(_ item: NSMenuItem) {
            guard actions != nil, let command = item.representedObject as? NotchTools.AIEditCommand else { return }
            tools?.toggleAIEdit(command)
        }
        @objc private func openDictations() { tools?.openDictations() }
        @objc private func toggleCleanUp() { tools?.toggleCleanUp() }
        @objc private func showControls() { tools?.showControls() }
        @objc private func togglePresenting() {
            guard let tools else { return }
            tools.setHideState(tools.hideState() == .hiddenWhilePresenting ? .shown : .hiddenWhilePresenting)
        }
        @objc private func hide(_ item: NSMenuItem) {
            tools?.setHideState(
                item.representedObject as? String == "hour" ? .hiddenForOneHour : .hiddenUntilNextLaunch)
        }
        @objc private func showHalo() { tools?.setHideState(.shown) }
        @objc private func openMain() { openWindow() }
        @objc private func openTodayNote() { openToday?() }
        @objc private func openRecoveredDictations() {
            if let id = content.recoveredID { openRecovered(id) }
        }
        @objc private func showDiagnostics() { openDiagnostics() }
        @objc private func showShortcuts() { openShortcuts() }
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = Menu()
    private let menuWillShow: () -> Void
    private var layout = Layout.make(attention: false, onboardingComplete: true)
    private var onboardingComplete = true
    private var content = Content()
    private var shortcuts = ShortcutLookup.fixed()
    private var imageName: String?
    /// Hide While Presenting is on: the image carries the `eye.slash` badge (improve-notch-island D8).
    private var presenting = false

    /// `menuWillShow` runs before the menu opens, so the caller can check health and call `update`.
    init(
        openWindow: @escaping () -> Void, openOnboarding: @escaping () -> Void, openDiagnostics: @escaping () -> Void,
        menuWillShow: @escaping () -> Void
    ) {
        self.menuWillShow = menuWillShow
        super.init()
        menu.openWindow = openWindow
        menu.openOnboarding = openOnboarding
        menu.openDiagnostics = openDiagnostics
        menu.menu.delegate = self
        statusItem.menu = menu.menu
        render()
    }

    /// The dictation commands and the recorded shortcuts; set once the dictation pipeline exists.
    func attach(_ actions: Actions, shortcuts: ShortcutLookup) {
        menu.actions = actions
        self.shortcuts = shortcuts
        render()
    }

    /// The notch's tools the menu shares (D21), set once they exist.
    func attach(tools: Tools) {
        menu.tools = tools
        render()
    }

    /// The menu as it opens now, submenus included: More copies its rows while the status item is hidden (D7).
    func preparedMenu() -> NSMenu {
        menuWillShow()
        menu.refreshTools(withSubmenus: true)
        return menu.menu
    }

    func update(attention: Bool, onboardingComplete: Bool) {
        self.onboardingComplete = onboardingComplete
        layout = Layout.make(attention: attention, onboardingComplete: onboardingComplete)
        render()
    }

    func update(dictation: Dictation, meeting: Meeting? = nil) {
        content = Content.make(dictation, meeting: meeting)
        render()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu.menu else { return }
        menuWillShow()
        self.menu.refreshTools(withSubmenus: true)
        self.menu.refreshQuickAskChord()
        self.menu.refreshAskRows()
    }

    /// The meeting items keep what they showed while the menu is open (add-notch-meetings D8).
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu.menu else { return }
        self.menu.isOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu.menu else { return }
        // AppKit sends the chosen item's action after this; it must act on what the item showed, so the items catch
        // up only on the next turn.
        Task { @MainActor [weak self] in
            self?.menu.isOpen = false
            self?.render()
        }
    }

    /// The status item's window, for `StatusItemPlacement` (D7).
    var buttonWindow: NSWindow? { statusItem.button?.window }

    /// Pops the full status menu up at a point in global coordinates: More, and a secondary click on the notch
    /// (D7, D12).
    func popUpMenu(at point: CGPoint) {
        preparedMenu().popUp(positioning: nil, at: point, in: nil)
    }

    private func render() {
        menu.update(layout: layout, onboardingComplete: onboardingComplete, content: content, shortcuts: shortcuts)
        guard let button = statusItem.button else { return }
        button.setAccessibilityLabel(
            presenting ? "\(content.accessibilityLabel), hidden while presenting" : content.accessibilityLabel)
        let name = presenting ? content.imageName + Self.presentingSuffix : content.imageName
        if name != imageName {
            imageName = name
            // No explicit size: the 1x and 2x files at 72 dpi make an 18 pt image.
            if let base = Bundle.main.image(forResource: content.imageName) {
                let image = presenting ? Self.presentingBadge(base) : base
                image.isTemplate = true
                button.image = image
            } else {
                HaloLog.ui.error(
                    "menu bar image \(self.content.imageName, privacy: .public) is missing; showing a text title")
                button.image = nil
            }
        }
        let title = Self.buttonTitle(hasImage: button.image != nil, meetingTimer: content.meetingTimer)
        if button.title != title {
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)])
        }
        statusItem.length = title.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
    }

    /// The text beside the mark: the open meeting's timer, which stays through a dictation and while presenting
    /// (#195), or "Halo" when the image is missing.
    static func buttonTitle(hasImage: Bool, meetingTimer: String?) -> String {
        [hasImage ? nil : "Halo", meetingTimer].compactMap(\.self).joined(separator: " ")
    }

    /// What the button shows now, for tests.
    var buttonTitle: String { statusItem.button?.title ?? "" }

    static let presentingSuffix = "+presenting"

    /// The template image with an `eye.slash` badge composed at run time in its lower right, cut out of the mark so
    /// it reads at 18 pt (D8). Template, so the menu bar tints both.
    static func presentingBadge(_ base: NSImage) -> NSImage {
        let size = base.size
        let config = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
        let symbol = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            guard let symbol else { return true }
            let badge = CGRect(
                x: rect.maxX - symbol.size.width - 1, y: rect.minY + 1, width: symbol.size.width,
                height: symbol.size.height)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(roundedRect: badge.insetBy(dx: -1, dy: -1), xRadius: 2, yRadius: 2).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            symbol.draw(in: badge)
            return true
        }
        image.isTemplate = true
        return image
    }
}

extension StatusItemController: NotchStatusSink {
    func setPresentingBadge(_ on: Bool) {
        guard presenting != on else { return }
        presenting = on
        render()
    }

    func setNoticeLine(_ notice: HaloNotice?, center: NoticeCenter) {
        menu.setNoticeLine(notice, center: center)
    }
}
