import AppKit
import HaloCore
import HaloPlatform
import HaloUI

/// The menu bar item (design.md D4, add-dictation D11). The button shows the template Halo image, and the image with
/// the capture dot while a dictation listens. Until onboarding is complete "Finish Setting Up Halo…" takes Open
/// Halo's place, because onboarding replaces the main window (D12); after it, "Halo Needs Attention" leads while a
/// check needs the user and stands in for Diagnostics…, which it opens, so Open Halo stays
/// (add-permissions-onboarding D11). The dictation items follow the lead: Start or Stop, Pause or Resume, the last
/// outcome's notice, Paste and Copy Last Transcript with their recorded chords and their Option alternates that use the
/// words as spoken (add-dictation-cleanup D9), and the engine line.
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
        var lastOutcome: DictationOutcome?
        var lastOutcomeDate: Date?
        var transcript: LastTranscript?
        /// The latest speech service status; nil until it answers.
        var speech: SpeechServiceStatus?
        var language: DictationLanguage = .en
        /// The newest recovered dictation while the recovered flag is set (add-dictation-history D4); nil hides
        /// "Recovered Dictations".
        var recoveredID: String?
        /// Whether a dictation is kept in Dictations now (history on and the library open), which words the
        /// no-field notice (add-dictation-history D13).
        var keepsDictations = false
        /// Hide Halo is on: dictation shows on neither the island nor the bar until Show Halo.
        var hidden = false
        /// How the dictation key listens, checked in Choose how Halo listens.
        var keyBehavior: DictationKeyBehavior = .hold
    }

    /// What the button and the dictation items show, from `Dictation` (D11, D14).
    struct Content: Equatable {
        static let plainImage = "halo-menubar-18"
        static let listeningImage = "halo-menubar-listening-18"
        /// How long the last outcome's notice stays in the menu.
        static let noticeAge: TimeInterval = 120

        var imageName = plainImage
        var accessibilityLabel = "Halo"
        /// A session listens or is paused: the first dictation item stops it.
        var sessionActive = false
        /// "Start Dictation" or "Stop Dictation".
        var dictationTitle: String { sessionActive ? "Stop Dictation" : "Start Dictation" }
        /// "Pause Dictation" or "Resume Dictation" for a locked session; nil hides the item.
        var pauseTitle: String?
        /// The last outcome's notice line; nil hides it.
        var notice: String?
        /// Paste and Copy Last Transcript are enabled.
        var hasTranscript = false
        var engineLine = "Speech model not ready"
        /// The dictation "Recovered Dictations" selects; nil hides the item.
        var recoveredID: String?
        /// Hide Halo is on, so the item offers Show Halo.
        var hidden = false
        var keyBehavior: DictationKeyBehavior = .hold
        /// "Hide Halo", or "Show Halo" while hidden.
        var hideTitle: String { hidden ? "Show Halo" : "Hide Halo" }

        static func make(_ dictation: Dictation, now: Date) -> Content {
            var content = Content()
            switch dictation.state {
            case .listening(let mode, _):
                content.imageName = listeningImage
                content.accessibilityLabel = "Halo, listening"
                content.sessionActive = true
                if mode != .pushToTalk { content.pauseTitle = "Pause Dictation" }
            case .paused:
                content.accessibilityLabel = "Halo, paused"
                content.sessionActive = true
                content.pauseTitle = "Resume Dictation"
            case .idle, .finalizing, .inserted, .failed: break
            }
            if let date = dictation.lastOutcomeDate, now.timeIntervalSince(date) < noticeAge,
                let outcome = dictation.lastOutcome
            {
                content.notice = notice(
                    outcome, keptCancel: dictation.transcript?.cancelled == true, saved: dictation.keepsDictations)
            }
            content.hasTranscript = dictation.transcript != nil
            content.recoveredID = dictation.recoveredID
            content.hidden = dictation.hidden
            content.keyBehavior = dictation.keyBehavior
            if let engine = dictation.speech?.engine(for: dictation.language) {
                content.engineLine = "\(engine.displayName) · On this Mac"
            }
            return content
        }

        /// The notice for a failure, or for a cancel that kept its transcript (D14); nil for the rest.
        static func notice(_ outcome: DictationOutcome, keptCancel: Bool, saved: Bool = false) -> String? {
            switch outcome {
            case .inserted, .discarded: nil
            case .cancelled: keptCancel ? "Cancelled. Use Paste Last Transcript to insert it anyway." : nil
            case .failed(.copiedInstead(.noTextField, _)): FloatingBarNotice.noTextField(saved: saved).message
            case .failed(.copiedInstead): "Copied. Press ⌘V to paste."
            case .failed(.notInserted(.focusChanged, _)): "Not inserted: you switched apps. Use Paste Last Transcript."
            case .failed(.notInserted(.pausedTooLong, _)):
                "Paused too long, so not inserted. Use Paste Last Transcript."
            case .failed(.notInserted(.interrupted, _)): "Interrupted by sleep. Use Paste Last Transcript."
            case .failed(.notInserted(.secureField, _)): "Not typed into a password field."
            case .failed(.notInserted(.pasteboardRejected, _)): FloatingBarNotice.pasteboardRejected.message
            case .failed(.microphoneUnavailable): "Microphone unavailable."
            case .failed(.noSpeechEngine): "The speech model isn't ready yet."
            case .failed(.transcriptionFailed): "Couldn't transcribe that."
            case .failed(.nothingHeard): nil
            }
        }
    }

    /// The dictation commands the menu sends; nil when no dictation runs (a test host).
    struct Actions {
        var start: () -> Void
        var stop: () -> Void
        var togglePause: () -> Void
        var pasteLast: () -> Void
        var copyLast: () -> Void
        /// The Option alternates: the raw words, before cleanup (`LastTranscript.rawText`).
        var pasteLastAsSpoken: () -> Void = {}
        var copyLastAsSpoken: () -> Void = {}
        /// Sets how the dictation key listens (Choose how Halo listens).
        var setKeyBehavior: (DictationKeyBehavior) -> Void = { _ in }
        /// Hides Halo's dictation surfaces (true) or shows them again (false).
        var setHidden: (Bool) -> Void = { _ in }
        var insertNow: () -> Void = {}
        var cancelDictation: () -> Void = {}
        /// Teach Halo the selected word (add-personalization D13), and whether there is an app to read it from.
        var teachHalo: () -> Void = {}
        var canTeach: () -> Bool = { false }
    }

    /// The menu itself, apart from the status bar so tests can build it (D11 order).
    final class Menu: NSObject, NSMenuItemValidation {
        let menu = NSMenu()
        let leadItem = NSMenuItem(title: "", action: #selector(openLead), keyEquivalent: "")
        let recoveredItem = NSMenuItem(
            title: "Recovered Dictations", action: #selector(openRecoveredDictations), keyEquivalent: "")
        let dictationItem = NSMenuItem(title: "", action: #selector(startOrStop), keyEquivalent: "")
        let pauseItem = NSMenuItem(title: "", action: #selector(togglePause), keyEquivalent: "")
        /// Disabled text: no action.
        let noticeItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let pasteItem = NSMenuItem(title: "Paste Last Transcript", action: #selector(pasteLast), keyEquivalent: "")
        let copyItem = NSMenuItem(title: "Copy Last Transcript", action: #selector(copyLast), keyEquivalent: "")
        let teachItem = NSMenuItem(
            title: "Teach Halo the Selected Word", action: #selector(teachHalo), keyEquivalent: "")
        /// Shown in place of its primary while Option is held (add-dictation-cleanup D9).
        let pasteSpokenItem = NSMenuItem(
            title: "Paste Last Transcript as Spoken", action: #selector(pasteLastAsSpoken), keyEquivalent: "")
        let copySpokenItem = NSMenuItem(
            title: "Copy Last Transcript as Spoken", action: #selector(copyLastAsSpoken), keyEquivalent: "")
        /// A submenu of the key behaviors, the current one checked. No meeting item until meeting capture ships.
        let modeItem = NSMenuItem(title: "Choose how Halo listens", action: nil, keyEquivalent: "")
        let holdItem = NSMenuItem(
            title: DictationSettingsViewState.KeyBehavior.hold.title, action: #selector(chooseHold), keyEquivalent: "")
        let tapItem = NSMenuItem(
            title: DictationSettingsViewState.KeyBehavior.tap.title, action: #selector(chooseTap), keyEquivalent: "")
        let hideItem = NSMenuItem(title: "Hide Halo", action: #selector(hideHalo), keyEquivalent: "")
        let insertItem = NSMenuItem(title: "Insert now", action: #selector(insertNow), keyEquivalent: "")
        let cancelItem = NSMenuItem(title: "Cancel dictation", action: #selector(cancelDictation), keyEquivalent: "")
        let engineItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let openItem = NSMenuItem(title: "Open Halo", action: #selector(openMain), keyEquivalent: "")
        /// Nil-targeted, like Halo › Settings…, so the app delegate opens the Settings window.
        let settingsItem = NSMenuItem(
            title: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: "")
        let diagnosticsItem = NSMenuItem(title: "Diagnostics…", action: #selector(showDiagnostics), keyEquivalent: "")

        var actions: Actions?
        /// The dictation key's name, used for the Start dictation accessibility label.
        var chord = "Fn"
        var openWindow: () -> Void = {}
        var openOnboarding: () -> Void = {}
        var openDiagnostics: () -> Void = {}
        /// Opens the main window on Dictations with the given dictation selected.
        var openRecovered: (String) -> Void = { _ in }
        private var onboardingComplete = true
        private var content = Content()

        override init() {
            super.init()
            let dictationItems = [
                dictationItem, pauseItem, noticeItem, pasteItem, pasteSpokenItem, copyItem, copySpokenItem, teachItem,
                modeItem, hideItem, insertItem, cancelItem, engineItem,
            ]
            teachItem.toolTip = "In apps Halo can't read, copy the word first."
            for item in [pasteSpokenItem, copySpokenItem] {
                item.isAlternate = true
                item.keyEquivalentModifierMask = .option
                item.setAccessibilityLabel(item.title)
            }
            modeItem.setAccessibilityLabel(modeItem.title)
            let modes = NSMenu(title: modeItem.title)
            for item in [holdItem, tapItem] {
                item.target = self
                modes.addItem(item)
            }
            modeItem.submenu = modes
            hideItem.setAccessibilityLabel(hideItem.title)
            insertItem.setAccessibilityLabel(insertItem.title)
            cancelItem.setAccessibilityLabel(cancelItem.title)
            pasteItem.setAccessibilityLabel("Paste last dictation again")
            copyItem.setAccessibilityLabel("Copy last dictation")
            for item in [leadItem, recoveredItem] + dictationItems + [openItem, diagnosticsItem]
            where item.action != nil {
                item.target = self
            }
            for item in [leadItem, recoveredItem] + dictationItems { menu.addItem(item) }
            menu.addItem(.separator())
            for item in [openItem, settingsItem, diagnosticsItem] { menu.addItem(item) }
            menu.addItem(.separator())
            menu.addItem(
                NSMenuItem(title: "Quit Halo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        }

        /// Shows the layout, the dictation content and the recorded chords of Paste and Copy Last.
        func update(layout: Layout, onboardingComplete: Bool, content: Content, shortcuts: ShortcutLookup) {
            self.onboardingComplete = onboardingComplete
            self.content = content
            leadItem.title = layout.lead ?? ""
            leadItem.isHidden = layout.lead == nil
            recoveredItem.isHidden = content.recoveredID == nil
            openItem.isHidden = !layout.showsOpenHalo
            diagnosticsItem.isHidden = !layout.showsDiagnostics
            let dictation = actions != nil
            dictationItem.title = content.dictationTitle
            dictationItem.isHidden = !dictation
            pauseItem.title = content.pauseTitle ?? ""
            pauseItem.isHidden = !dictation || content.pauseTitle == nil
            noticeItem.title = content.notice ?? ""
            noticeItem.isHidden = !dictation || content.notice == nil
            for item in [pasteItem, pasteSpokenItem, copyItem, copySpokenItem, teachItem] { item.isHidden = !dictation }
            dictationItem.setAccessibilityLabel(
                content.sessionActive ? content.dictationTitle : "Start dictation, \(chord)")
            pauseItem.setAccessibilityLabel(
                content.pauseTitle == "Resume Dictation" ? "Resume dictation" : "Pause dictation")
            for item in [modeItem, hideItem] { item.isHidden = !dictation }
            // Insert and Cancel act on a running dictation only.
            for item in [insertItem, cancelItem] { item.isHidden = !dictation || !content.sessionActive }
            hideItem.title = content.hideTitle
            hideItem.setAccessibilityLabel(content.hideTitle)
            holdItem.state = content.keyBehavior == .hold ? .on : .off
            tapItem.state = content.keyBehavior == .tap ? .on : .off
            DictationShortcuts.apply(shortcuts.menuKey(.pasteLastTranscript), to: pasteItem)
            DictationShortcuts.apply(shortcuts.menuKey(.copyLastTranscript), to: copyItem)
            DictationShortcuts.apply(shortcuts.menuKey(.teachHalo), to: teachItem)
            for (alternate, primary) in [(pasteSpokenItem, pasteItem), (copySpokenItem, copyItem)] {
                alternate.keyEquivalent = primary.keyEquivalent
                alternate.keyEquivalentModifierMask = Self.alternateMask(primary.keyEquivalentModifierMask)
            }
            engineItem.title = content.engineLine
            engineItem.isHidden = !dictation
        }

        /// An alternate shares its primary's key and adds Option, so AppKit pairs them. AppKit folds the pair only
        /// when the masks differ, so a chord that already holds Option adds the first modifier it lacks instead.
        static func alternateMask(_ primary: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
            let extra = [NSEvent.ModifierFlags.option, .shift, .control, .command].first { !primary.contains($0) }
            return primary.union(extra ?? .option)
        }

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            switch menuItem {
            case pasteItem, copyItem, pasteSpokenItem, copySpokenItem: content.hasTranscript && actions != nil
            case dictationItem, pauseItem: actions != nil
            case teachItem: actions?.canTeach() ?? false
            default: true
            }
        }

        /// Finish Setting Up Halo… opens onboarding; Halo Needs Attention opens Diagnostics.
        @objc private func openLead() { onboardingComplete ? openDiagnostics() : openOnboarding() }

        @objc private func startOrStop() { content.sessionActive ? actions?.stop() : actions?.start() }

        @objc private func togglePause() { actions?.togglePause() }
        @objc private func pasteLast() { actions?.pasteLast() }
        @objc private func copyLast() { actions?.copyLast() }
        @objc private func teachHalo() { actions?.teachHalo() }
        @objc private func pasteLastAsSpoken() { actions?.pasteLastAsSpoken() }
        @objc private func copyLastAsSpoken() { actions?.copyLastAsSpoken() }
        @objc private func chooseHold() { actions?.setKeyBehavior(.hold) }
        @objc private func chooseTap() { actions?.setKeyBehavior(.tap) }
        @objc private func hideHalo() { actions?.setHidden(!content.hidden) }
        @objc private func insertNow() { actions?.insertNow() }
        @objc private func cancelDictation() { actions?.cancelDictation() }
        @objc private func openMain() { openWindow() }
        @objc private func openRecoveredDictations() {
            if let id = content.recoveredID { openRecovered(id) }
        }
        @objc private func showDiagnostics() { openDiagnostics() }
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = Menu()
    private let menuWillShow: () -> Void
    private var layout = Layout.make(attention: false, onboardingComplete: true)
    private var onboardingComplete = true
    private var content = Content()
    private var shortcuts = ShortcutLookup.fixed()
    private var imageName: String?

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

    func update(attention: Bool, onboardingComplete: Bool) {
        self.onboardingComplete = onboardingComplete
        layout = Layout.make(attention: attention, onboardingComplete: onboardingComplete)
        render()
    }

    func update(dictation: Dictation, now: Date = Date()) {
        content = Content.make(dictation, now: now)
        render()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { menuWillShow() }

    private func render() {
        menu.update(layout: layout, onboardingComplete: onboardingComplete, content: content, shortcuts: shortcuts)
        guard let button = statusItem.button else { return }
        button.setAccessibilityLabel(content.accessibilityLabel)
        guard content.imageName != imageName else { return }
        imageName = content.imageName
        // No explicit size: the 1x and 2x files at 72 dpi make an 18 pt image.
        if let image = Bundle.main.image(forResource: content.imageName) {
            image.isTemplate = true
            button.image = image
            button.title = ""
            statusItem.length = NSStatusItem.squareLength
        } else {
            HaloLog.ui.error(
                "menu bar image \(self.content.imageName, privacy: .public) is missing; showing a text title")
            statusItem.length = NSStatusItem.variableLength
            button.image = nil
            button.title = "Halo"
        }
    }
}
