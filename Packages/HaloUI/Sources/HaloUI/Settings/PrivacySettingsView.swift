import SwiftUI

public enum DictationDeletion: Equatable, Sendable {
    case finished, failed, cleanupIncomplete
}

/// The Privacy pane: everything stays on this Mac, the permissions Halo asks for today, the one way data leaves
/// (model downloads), and delete controls for data that exists.
public struct PrivacySettingsViewState: Sendable, Equatable {
    public struct Permission: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var words: String
        public var status: HealthStatus
        public var actionTitle: String

        public init(id: String, name: String, words: String, status: HealthStatus, actionTitle: String) {
            self.id = id
            self.name = name
            self.words = words
            self.status = status
            self.actionTitle = actionTitle
        }
    }

    /// The "Dictation history" section (add-dictation-history D5): the two windows by id, the audio ids the picker
    /// offers for the current dictation window, and the shortening question while one is open.
    public struct History: Sendable, Equatable {
        public var keep: String
        public var audio: String
        /// The audio option ids shown, in picker order; the App passes `DictationKeep.audioChoices`.
        public var audioChoices: [String]
        /// The question asked before a shorter window deletes items; nil when none is open.
        public var confirmation: String?
        /// The library is open, so Delete All Dictations can act; the button is absent otherwise.
        public var canDeleteAll: Bool
        public var deletion: DictationDeletion
        /// True after a shorter choice was refused because the library is not open, so Halo could not count what it
        /// would delete; the pane says so under the pickers.
        public var needsLibrary: Bool

        public var deletionWarning: String? {
            switch deletion {
            case .finished: nil
            case .failed: "Couldn't delete your dictations. They are still on this Mac."
            case .cleanupIncomplete: DictationsCopy.deleteCleanupIncomplete
            }
        }

        public init(
            keep: String, audio: String, audioChoices: [String], confirmation: String? = nil, canDeleteAll: Bool = true,
            deletion: DictationDeletion = .finished, needsLibrary: Bool = false
        ) {
            self.keep = keep
            self.audio = audio
            self.audioChoices = audioChoices
            self.confirmation = confirmation
            self.canDeleteAll = canDeleteAll
            self.deletion = deletion
            self.needsLibrary = needsLibrary
        }

        /// 30 days (synthesis section 11), audio with the dictation, every audio choice offered.
        public static let defaults = History(
            keep: defaultKeep, audio: defaultAudio, audioChoices: audioOptions.map(\.id))
    }

    public struct Option: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
    }

    public var permissions: [Permission]
    public var hotkeyLine: String?
    public var history: History

    public static let statement = "Everything stays on this Mac."
    public static let statementDetail =
        "Halo has no account and no telemetry. Recordings, transcripts and settings stay on this Mac."
    public static let permissionsTitle = "Permissions"
    public static let leavesTitle = "Leaves this Mac"
    public static let offlineTitle = "Offline"
    public static let offlineDetail =
        "Stops model downloads and keeps what was already saved. Downloads paused by Offline resume only when you ask."
    public static let leavesDetail =
        "Model downloads. Halo downloads speech, cleanup and word boosting models from huggingface.co when you choose "
        + "Download or Re-download."
    public static let dataTitle = "On this Mac"
    /// What personalization keeps and what it reads (add-personalization D16, D18).
    public static let personalizationLine =
        "Dictionary, snippets and learned spellings are kept in your encrypted library. Names and text Halo reads on "
        + "screen are used for that dictation only; nothing read is kept unless it ends up in your dictated text."
    public static let deleteModelsTitle = "Delete Downloaded Models"
    public static let deleteModelsConfirm =
        "Delete every model Halo has downloaded? Dictation needs Parakeet Ultra, and you can download the models again later."
    /// Reset Settings, in Privacy and Advanced alike.
    public static let resetSettingsTitle = "Reset Settings"
    public static let resetSettingsConfirm =
        "Reset every Dictation setting (shortcuts, microphone, cleanup and learning included), the speech engine "
        + "choice, Always-on, dictation history and Ask to their defaults? Web search turns off and its saved address "
        + "and key are removed. Your dictionary, snippets, chats and downloaded models stay, and Halo asks before "
        + "deleting any dictation."
    public static let policyTitle = "Privacy Policy"
    public static let termsTitle = "Terms of Service"

    public static let historyTitle = "Dictation history"
    public static let keepTitle = "Keep dictations"
    public static let audioTitle = "Keep dictation audio"
    public static let historyFooter =
        "Encrypted on this Mac. Deleting removes the text, its index and its audio key."
    public static let deleteAllTitle = "Delete All Dictations…"
    public static let deleteAllConfirmTitle = "Delete All Dictations"
    public static let deleteAllConfirm =
        "Delete every dictation and its audio from this Mac? Meetings and notes stay. This can't be undone."
    public static let shortenConfirmTitle = "Delete Now"
    public static let needsLibrary =
        "Halo can't open its encrypted library right now, so it can't count what a shorter time would delete. "
        + "Your dictations and their audio keep their current times."

    /// The dictation windows, shortest to longest, then Don't keep. Ids are `DictationKeep`'s raw values.
    public static let keepOptions: [Option] = [
        Option(id: "oneDay", title: "24 hours"),
        Option(id: "sevenDays", title: "7 days"),
        Option(id: "thirtyDays", title: "30 days"),
        Option(id: "forever", title: "Forever"),
        Option(id: "off", title: "Don't keep"),
    ]

    /// The audio windows, shortest to longest. Ids are `DictationAudioKeep`'s raw values.
    public static let audioOptions: [Option] = [
        Option(id: "untilTranscribed", title: "Until transcribed"),
        Option(id: "oneDay", title: "24 hours"),
        Option(id: "sevenDays", title: "7 days"),
        Option(id: "thirtyDays", title: "30 days"),
        Option(id: "sameAsDictations", title: "Same as dictations"),
    ]

    public static let defaultKeep = "thirtyDays"
    public static let defaultAudio = "sameAsDictations"

    /// "Delete 12 dictations older than 7 days now?"
    public static func shortenDictations(count: Int, window: String) -> String {
        "Delete \(count) \(count == 1 ? "dictation" : "dictations") older than \(window) now?"
    }

    /// "Delete the audio of 12 dictations older than 24 hours now? The text stays."
    public static func shortenAudio(count: Int, window: String) -> String {
        "Delete the audio of \(count) \(count == 1 ? "dictation" : "dictations") older than \(window) now? The text stays."
    }

    /// Until transcribed deletes the audio of every transcribed dictation.
    public static func shortenAudioUntilTranscribed(count: Int) -> String {
        "Delete the audio of \(count) transcribed \(count == 1 ? "dictation" : "dictations") now? The text stays."
    }

    /// The audio options the picker shows, in order.
    public var shownAudioOptions: [Option] {
        Self.audioOptions.filter { history.audioChoices.contains($0.id) }
    }

    public init(permissions: [Permission], hotkeyLine: String?, history: History = .defaults) {
        self.permissions = permissions
        self.hotkeyLine = hotkeyLine
        self.history = history
    }

    public static func make(_ input: PrivacySettingsInput, history: History = .defaults) -> PrivacySettingsViewState {
        PrivacySettingsViewState(
            permissions: [
                Permission(
                    id: "microphone", name: "Microphone", words: input.microphoneWords,
                    status: input.microphoneStatus, actionTitle: "Open Microphone Settings"),
                Permission(
                    id: "typing", name: input.typingName, words: input.typingWords, status: input.typingStatus,
                    actionTitle: "Open \(input.typingName) Settings"),
                Permission(
                    id: "inputMonitoring", name: "Input Monitoring", words: input.inputMonitoringWords,
                    status: input.inputMonitoringStatus, actionTitle: "Open Input Monitoring Settings"),
            ],
            hotkeyLine: input.hotkeyLine,
            history: history
        )
    }
}

/// Permission words the App maps from a health report. Meeting audio is absent until that feature exists.
public struct PrivacySettingsInput: Sendable, Equatable {
    public var microphoneWords: String
    public var microphoneStatus: HealthStatus
    public var typingName: String
    public var typingWords: String
    public var typingStatus: HealthStatus
    public var inputMonitoringWords: String
    public var inputMonitoringStatus: HealthStatus
    public var hotkeyLine: String?

    public init(
        microphoneWords: String, microphoneStatus: HealthStatus, typingName: String, typingWords: String,
        typingStatus: HealthStatus, inputMonitoringWords: String, inputMonitoringStatus: HealthStatus,
        hotkeyLine: String?
    ) {
        self.microphoneWords = microphoneWords
        self.microphoneStatus = microphoneStatus
        self.typingName = typingName
        self.typingWords = typingWords
        self.typingStatus = typingStatus
        self.inputMonitoringWords = inputMonitoringWords
        self.inputMonitoringStatus = inputMonitoringStatus
        self.hotkeyLine = hotkeyLine
    }
}

public struct PrivacySettingsActions: Sendable {
    public var openPermission: @MainActor @Sendable (String) -> Void
    public var openPolicy: @MainActor @Sendable () -> Void
    public var openTerms: @MainActor @Sendable () -> Void
    public var deleteModels: @MainActor @Sendable () -> Void
    public var resetSettings: @MainActor @Sendable () -> Void
    /// Asks for a dictation window by id; the App applies it, or asks first when it would delete items.
    public var setKeep: @MainActor @Sendable (String) -> Void
    public var setAudio: @MainActor @Sendable (String) -> Void
    /// Answers the open shortening question.
    public var confirmHistoryChange: @MainActor @Sendable () -> Void
    public var cancelHistoryChange: @MainActor @Sendable () -> Void
    public var deleteAllDictations: @MainActor @Sendable () -> Void

    public init(
        openPermission: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        openPolicy: @escaping @MainActor @Sendable () -> Void = {},
        openTerms: @escaping @MainActor @Sendable () -> Void = {},
        deleteModels: @escaping @MainActor @Sendable () -> Void = {},
        resetSettings: @escaping @MainActor @Sendable () -> Void = {},
        setKeep: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setAudio: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        confirmHistoryChange: @escaping @MainActor @Sendable () -> Void = {},
        cancelHistoryChange: @escaping @MainActor @Sendable () -> Void = {},
        deleteAllDictations: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.openPermission = openPermission
        self.openPolicy = openPolicy
        self.openTerms = openTerms
        self.deleteModels = deleteModels
        self.resetSettings = resetSettings
        self.setKeep = setKeep
        self.setAudio = setAudio
        self.confirmHistoryChange = confirmHistoryChange
        self.cancelHistoryChange = cancelHistoryChange
        self.deleteAllDictations = deleteAllDictations
    }
}

public struct PrivacySettingsView: View {
    private typealias S = PrivacySettingsViewState

    private let state: PrivacySettingsViewState
    private let actions: PrivacySettingsActions
    private let offline: Binding<Bool>?
    private let askWebAvailable: Bool
    @State private var confirm: Confirm?

    public init(
        state: PrivacySettingsViewState, actions: PrivacySettingsActions, offline: Binding<Bool>? = nil,
        askWebAvailable: Bool = false
    ) {
        self.state = state
        self.actions = actions
        self.offline = offline
        self.askWebAvailable = askWebAvailable
    }

    private var offlineDetail: String {
        askWebAvailable
            ? S.offlineDetail + " Offline also cancels Ask web searches. Review a new query to search again."
            : S.offlineDetail
    }

    public var body: some View {
        SettingsPane {
            Section {
                Text(askWebAvailable ? "Your library stays on this Mac." : S.statement)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                SettingsLine(text: S.statementDetail)
            }
            Section {
                ForEach(state.permissions) { permission in
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        StatusGlyph(permission.status)
                        Text(permission.name)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                        Spacer(minLength: HaloTokens.Spacing.sm)
                        Text(permission.words)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                        Button(permission.actionTitle) { actions.openPermission(permission.id) }
                    }
                }
                if let line = state.hotkeyLine {
                    SettingsLine(text: line)
                }
            } header: {
                Text(S.permissionsTitle)
            }
            history
            Section {
                if let offline {
                    Toggle(S.offlineTitle, isOn: offline)
                        .accessibilityHint(offlineDetail)
                    SettingsLine(text: offlineDetail)
                }
                SettingsLine(text: S.leavesDetail)
                if askWebAvailable {
                    SettingsLine(text: "Ask web search sends the public query you approve to your chosen provider.")
                }
            } header: {
                Text(S.leavesTitle)
            }
            Section {
                SettingsLine(text: S.personalizationLine)
                Button(S.policyTitle) { actions.openPolicy() }
                Button(S.termsTitle) { actions.openTerms() }
                Button(S.deleteModelsTitle, role: .destructive) { confirm = .deleteModels }
                Button(S.resetSettingsTitle, role: .destructive) { confirm = .resetSettings }
            } header: {
                Text(S.dataTitle)
            }
        }
        // Halo's own sheet, not the system dialog: its destructive button measured below 4.5:1 (#119).
        .sheet(item: $confirm) { asked in
            HaloDestructiveConfirmation(
                title: asked.title, message: asked.message, confirmTitle: asked.title,
                cancel: { confirm = nil },
                confirm: {
                    switch asked {
                    case .deleteModels: actions.deleteModels()
                    case .resetSettings: actions.resetSettings()
                    case .deleteAll: actions.deleteAllDictations()
                    }
                    confirm = nil
                })
        }
        .sheet(isPresented: shortening) {
            if let question = state.history.confirmation {
                // The model clears the choice after the action. Dismissing first would send Cancel through the binding.
                HaloDestructiveConfirmation(
                    title: question, confirmTitle: S.shortenConfirmTitle,
                    cancel: actions.cancelHistoryChange, confirm: actions.confirmHistoryChange)
            }
        }
    }

    private var history: some View {
        Section {
            Picker(S.keepTitle, selection: binding(state.history.keep, actions.setKeep)) {
                ForEach(S.keepOptions) { Text($0.title).tag($0.id) }
            }
            Picker(S.audioTitle, selection: binding(state.history.audio, actions.setAudio)) {
                ForEach(state.shownAudioOptions) { Text($0.title).tag($0.id) }
            }
            if state.history.needsLibrary {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    StatusGlyph(.attention)
                    SettingsLine(text: S.needsLibrary)
                }
                .accessibilityElement(children: .combine)
            }
            if state.history.canDeleteAll {
                Button(S.deleteAllTitle, role: .destructive) { confirm = .deleteAll }
                if let warning = state.history.deletionWarning {
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        StatusGlyph(.attention)
                        SettingsLine(text: warning)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Text(S.historyTitle)
        } footer: {
            SettingsLine(text: S.historyFooter)
        }
    }

    /// The pane's destructive confirmations.
    private enum Confirm: Identifiable {
        case deleteModels, resetSettings, deleteAll

        var id: Self { self }

        var title: String {
            switch self {
            case .deleteModels: S.deleteModelsTitle
            case .resetSettings: S.resetSettingsTitle
            case .deleteAll: S.deleteAllConfirmTitle
            }
        }

        var message: String {
            switch self {
            case .deleteModels: S.deleteModelsConfirm
            case .resetSettings: S.resetSettingsConfirm
            case .deleteAll: S.deleteAllConfirm
            }
        }
    }

    /// Open while the App holds a shortening question. Dismissing it any other way than its buttons (Escape) counts
    /// as Cancel; the App ignores a Cancel after the question was already answered.
    private var shortening: Binding<Bool> {
        let cancel = actions.cancelHistoryChange
        return Binding(
            get: { state.history.confirmation != nil },
            set: { presented in
                if !presented { Task { @MainActor in cancel() } }
            })
    }
}
