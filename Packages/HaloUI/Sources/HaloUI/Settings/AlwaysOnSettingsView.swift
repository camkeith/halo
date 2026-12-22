import SwiftUI

/// Settings › Always-on (add-always-on D11, task 5.7): the switch, the state line with Resume, the two shortcuts,
/// Keep what was heard, Keep audio, the space used, Delete All Conversations… and a link to the Privacy Policy.
/// Pure values: the App's `AlwaysOnSettingsModel` builds this and does the work.
public struct AlwaysOnSettingsViewState: Sendable, Equatable {
    /// A picker choice; the ids are `AlwaysOnTextRetention`'s and `AlwaysOnAudioRetention`'s raw values.
    public struct Option: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// What the state line offers (`AlwaysOnState.offeredAction`).
    public enum Offer: Sendable, Equatable {
        /// Paused by the owner, or waiting after an unexpected quit: a Resume button.
        case resume
        /// An automatic reason: it comes back by itself, so no button.
        case waits
    }

    /// The switch is on: Always-on is recording or paused.
    public var isOn: Bool
    /// The state line: "Recording", or the shown reason's words. Nil while Off.
    public var stateLine: String?
    /// Nil while Off or recording.
    public var offer: Offer?
    public var textRetention: String
    public var audioRetention: String
    /// The space the conversations use, already formatted ("1.2 GB"); nil while it is unknown.
    public var spaceUsed: String?
    /// A shorter window would erase something now: the question to ask first.
    public var confirmation: String?
    /// What a shorter window would erase could not be counted, so it was not changed.
    public var shortenFailed: Bool
    /// The library is open, so Delete All Conversations… can run.
    public var canDeleteAll: Bool
    public var deleteAllFailed: Bool

    public init(
        isOn: Bool = false, stateLine: String? = nil, offer: Offer? = nil, textRetention: String = "ninetyDays",
        audioRetention: String = "oneDay", spaceUsed: String? = nil, confirmation: String? = nil,
        shortenFailed: Bool = false, canDeleteAll: Bool = false, deleteAllFailed: Bool = false
    ) {
        self.isOn = isOn
        self.stateLine = stateLine
        self.offer = offer
        self.textRetention = textRetention
        self.audioRetention = audioRetention
        self.spaceUsed = spaceUsed
        self.confirmation = confirmation
        self.shortenFailed = shortenFailed
        self.canDeleteAll = canDeleteAll
        self.deleteAllFailed = deleteAllFailed
    }

    public static let recordingTitle = "Recording"
    public static let switchTitle = "Record what Halo hears"
    public static let switchFooter =
        "While this is on and your Mac is awake and unlocked, Halo records the speech your microphone picks up, "
        + "including other people's, and writes the transcript when a conversation ends. Everything stays encrypted "
        + "on this Mac."
    public static let recordingLine = "Recording"
    public static let resumeTitle = "Resume"

    public static let shortcutsTitle = "Shortcuts"
    public static let toggleShortcutTitle = "Turn Always-on on or off"
    public static let pauseShortcutTitle = "Pause or resume Always-on"

    public static let keepingTitle = "Keeping"
    public static let keepTextTitle = "Keep what was heard"
    public static let keepAudioTitle = "Keep Always-on audio"
    public static let keepingFooter =
        "Encrypted on this Mac. Deleted conversations wait in Trash for 30 days, and both windows keep applying "
        + "there. Halo deletes the audio even if it has not finished the transcript."
    public static let spaceUsedTitle = "Space used"
    public static let deleteAllTitle = "Delete All Conversations…"
    public static let deleteAllConfirmTitle = "Delete All Conversations"
    public static let deleteAllConfirm =
        "Every conversation moves to the Trash with its audio, and Halo erases them in 30 days. Erase Immediately "
        + "removes them from this Mac now and can't be undone. Dictations, meetings and notes stay."
    public static let deleteAllMoveToTrash = "Move to Trash"
    public static let deleteAllErase = "Erase Immediately"
    public static let deleteAllFailedLine = "Couldn't delete the conversations. They are still on this Mac."
    public static let shortenConfirmTitle = "Delete Now"
    public static let shortenFailedLine =
        "Couldn't check what a shorter time would delete, so nothing changed. Try again."

    public static let privacyTitle = "Privacy"
    public static let policyTitle = "Privacy Policy"
    public static let policyLine =
        "Always-on records people who may not know that Halo is running. Turn it on only where you may lawfully "
        + "record everyone it can hear."

    /// Keep what was heard, shortest to longest. Ids are `AlwaysOnTextRetention`'s raw values.
    public static let textOptions: [Option] = [
        Option(id: "thirtyDays", title: "30 days"),
        Option(id: "ninetyDays", title: "90 days"),
        Option(id: "oneYear", title: "1 year"),
        Option(id: "forever", title: "Forever"),
    ]

    /// Keep audio, shortest to longest. Ids are `AlwaysOnAudioRetention`'s raw values.
    public static let audioOptions: [Option] = [
        Option(id: "oneHour", title: "1 hour"),
        Option(id: "sixHours", title: "6 hours"),
        Option(id: "oneDay", title: "24 hours"),
        Option(id: "threeDays", title: "3 days"),
        Option(id: "sevenDays", title: "7 days"),
    ]

    /// "Delete the words of 3 conversations older than 30 days now? This can't be undone."
    public static func shortenText(count: Int, window: String) -> String {
        "Delete the words of \(count) \(count == 1 ? "conversation" : "conversations") older than \(window) now? "
            + "This can't be undone."
    }

    /// "Delete the audio of 3 conversations older than 1 hour now? The words stay."
    public static func shortenAudio(count: Int, window: String) -> String {
        "Delete the audio of \(count) \(count == 1 ? "conversation" : "conversations") older than \(window) now? "
            + "The words stay."
    }
}

public struct AlwaysOnSettingsActions: Sendable {
    /// The owner turned Always-on on (true) or off. On goes through the consent sheet when it is needed (D5).
    public var setOn: @MainActor @Sendable (Bool) -> Void
    public var resume: @MainActor @Sendable () -> Void
    public var setTextRetention: @MainActor @Sendable (String) -> Void
    public var setAudioRetention: @MainActor @Sendable (String) -> Void
    public var confirmShorterWindow: @MainActor @Sendable () -> Void
    public var cancelShorterWindow: @MainActor @Sendable () -> Void
    /// Moves every conversation to Trash.
    public var deleteAll: @MainActor @Sendable () -> Void
    /// Erases them now.
    public var eraseAll: @MainActor @Sendable () -> Void
    public var openPolicy: @MainActor @Sendable () -> Void

    public init(
        setOn: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        resume: @escaping @MainActor @Sendable () -> Void = {},
        setTextRetention: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setAudioRetention: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        confirmShorterWindow: @escaping @MainActor @Sendable () -> Void = {},
        cancelShorterWindow: @escaping @MainActor @Sendable () -> Void = {},
        deleteAll: @escaping @MainActor @Sendable () -> Void = {},
        eraseAll: @escaping @MainActor @Sendable () -> Void = {},
        openPolicy: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.setOn = setOn
        self.resume = resume
        self.setTextRetention = setTextRetention
        self.setAudioRetention = setAudioRetention
        self.confirmShorterWindow = confirmShorterWindow
        self.cancelShorterWindow = cancelShorterWindow
        self.deleteAll = deleteAll
        self.eraseAll = eraseAll
        self.openPolicy = openPolicy
    }
}

/// The Always-on pane. The two shortcut recorders come from the App (HaloPlatform's `ShortcutRecorder`), as the
/// Record meeting row does.
public struct AlwaysOnSettingsView: View {
    private typealias S = AlwaysOnSettingsViewState

    private let state: AlwaysOnSettingsViewState
    private let actions: AlwaysOnSettingsActions
    private let toggleRecorder: @MainActor () -> AnyView
    private let pauseRecorder: @MainActor () -> AnyView
    @State private var askingDeleteAll = false

    public init(
        state: AlwaysOnSettingsViewState, actions: AlwaysOnSettingsActions,
        toggleRecorder: @escaping @MainActor () -> AnyView = { AnyView(EmptyView()) },
        pauseRecorder: @escaping @MainActor () -> AnyView = { AnyView(EmptyView()) }
    ) {
        self.state = state
        self.actions = actions
        self.toggleRecorder = toggleRecorder
        self.pauseRecorder = pauseRecorder
    }

    public var body: some View {
        SettingsPane {
            Section {
                Toggle(isOn: binding(state.isOn, actions.setOn)) {
                    Text(S.switchTitle)
                    Text(S.switchFooter).foregroundStyle(HaloTokens.Color.ink2.color)
                }
                if let line = state.stateLine {
                    if state.offer == .resume {
                        SettingsActionLine(text: line, title: S.resumeTitle) { actions.resume() }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(line) \(S.resumeTitle)")
                    } else {
                        SettingsLine(text: line)
                    }
                }
            } header: {
                Text(S.recordingTitle)
            }
            Section {
                LabeledContent(S.toggleShortcutTitle) { toggleRecorder() }
                LabeledContent(S.pauseShortcutTitle) { pauseRecorder() }
            } header: {
                Text(S.shortcutsTitle)
            }
            Section {
                Picker(S.keepTextTitle, selection: binding(state.textRetention, actions.setTextRetention)) {
                    ForEach(S.textOptions) { Text($0.title).tag($0.id) }
                }
                Picker(S.keepAudioTitle, selection: binding(state.audioRetention, actions.setAudioRetention)) {
                    ForEach(S.audioOptions) { Text($0.title).tag($0.id) }
                }
                if state.shortenFailed { attention(S.shortenFailedLine) }
                if let used = state.spaceUsed {
                    LabeledContent(S.spaceUsedTitle) {
                        Text(used)
                            .haloTextStyle(HaloTokens.Typography.monoMeta)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                }
                if state.canDeleteAll {
                    Button(S.deleteAllTitle, role: .destructive) { askingDeleteAll = true }
                    if state.deleteAllFailed { attention(S.deleteAllFailedLine) }
                }
            } header: {
                Text(S.keepingTitle)
            } footer: {
                SettingsLine(text: S.keepingFooter)
            }
            Section {
                SettingsLine(text: S.policyLine)
                Button(S.policyTitle) { actions.openPolicy() }
            } header: {
                Text(S.privacyTitle)
            }
        }
        // Halo's own sheet, not the system dialog, as Privacy's deletions are (#119): Move to Trash is the choice
        // that can be undone, Erase Immediately the destructive one.
        .sheet(isPresented: $askingDeleteAll) {
            HaloDestructiveConfirmation(
                title: S.deleteAllConfirmTitle, message: S.deleteAllConfirm, confirmTitle: S.deleteAllErase,
                cancel: { askingDeleteAll = false },
                confirm: {
                    actions.eraseAll()
                    askingDeleteAll = false
                },
                alternative: (
                    S.deleteAllMoveToTrash,
                    {
                        actions.deleteAll()
                        askingDeleteAll = false
                    }
                ))
        }
        .sheet(isPresented: shortening) {
            if let question = state.confirmation {
                // The model clears its held choice after the action; dismissing first would send Cancel through
                // the binding.
                HaloDestructiveConfirmation(
                    title: question, confirmTitle: S.shortenConfirmTitle,
                    cancel: actions.cancelShorterWindow, confirm: actions.confirmShorterWindow)
            }
        }
    }

    private func attention(_ line: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            StatusGlyph(.attention)
            SettingsLine(text: line)
        }
        .accessibilityElement(children: .combine)
    }

    private var shortening: Binding<Bool> {
        let cancel = actions.cancelShorterWindow
        return Binding(
            get: { state.confirmation != nil },
            set: { presented in
                if !presented { Task { @MainActor in cancel() } }
            })
    }
}
