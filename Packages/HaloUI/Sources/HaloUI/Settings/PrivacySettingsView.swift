import SwiftUI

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
        /// True after Delete All Dictations failed; the pane says so under the button.
        public var deleteAllFailed: Bool

        public init(
            keep: String, audio: String, audioChoices: [String], confirmation: String? = nil, canDeleteAll: Bool = true,
            deleteAllFailed: Bool = false
        ) {
            self.keep = keep
            self.audio = audio
            self.audioChoices = audioChoices
            self.confirmation = confirmation
            self.canDeleteAll = canDeleteAll
            self.deleteAllFailed = deleteAllFailed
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
    /// Writing Tools, Look Up, Translate and Services in Halo's own text (add-notes-editor D19); off by default.
    public var textServicesAllowed = false

    public static let textServicesTitle = "Allow Writing Tools, Look Up, Translate and Services in Halo's text"
    public static let textServicesLine =
        "Apple's text services can send text to Apple. Halo turns them off in its own text unless you allow them."

    public static let statement = "Everything stays on this Mac."
    public static let statementDetail =
        "Halo has no account and no telemetry. Recordings, transcripts and settings stay on this Mac."
    public static let permissionsTitle = "Permissions"
    public static let leavesTitle = "Leaves this Mac"
    public static let offlineTitle = "Offline"
    public static let offlineDetail =
        "Stops model downloads and remote images in notes, and keeps what was already saved. Downloads paused by Offline resume only when you ask."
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
    public static let resetSettingsTitle = "Reset Settings"
    public static let resetSettingsConfirm =
        "Reset dictation, dictation history and the speech engine choice to their defaults? Downloaded models "
        + "stay, and Halo asks before deleting any dictation."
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
    public static let deleteAllFailed = "Couldn't delete your dictations. They are still on this Mac."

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
    public var setTextServices: @MainActor @Sendable (Bool) -> Void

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
        deleteAllDictations: @escaping @MainActor @Sendable () -> Void = {},
        setTextServices: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }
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
        self.setTextServices = setTextServices
    }
}

public struct PrivacySettingsView: View {
    private typealias S = PrivacySettingsViewState

    private let state: PrivacySettingsViewState
    private let actions: PrivacySettingsActions
    private let offline: Binding<Bool>?
    @State private var confirmDelete = false
    @State private var confirmReset = false
    @State private var confirmDeleteAll = false

    public init(state: PrivacySettingsViewState, actions: PrivacySettingsActions, offline: Binding<Bool>? = nil) {
        self.state = state
        self.actions = actions
        self.offline = offline
    }

    public var body: some View {
        SettingsPane {
            Section {
                Text(S.statement)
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
                        .accessibilityHint(S.offlineDetail)
                    SettingsLine(text: S.offlineDetail)
                }
                SettingsLine(text: S.leavesDetail)
                Toggle(isOn: binding(state.textServicesAllowed, actions.setTextServices)) {
                    Text(S.textServicesTitle)
                    Text(S.textServicesLine)
                }
            } header: {
                Text(S.leavesTitle)
            }
            Section {
                SettingsLine(text: S.personalizationLine)
                Button(S.policyTitle) { actions.openPolicy() }
                Button(S.termsTitle) { actions.openTerms() }
                Button(S.deleteModelsTitle, role: .destructive) { confirmDelete = true }
                Button(S.resetSettingsTitle, role: .destructive) { confirmReset = true }
            } header: {
                Text(S.dataTitle)
            }
        }
        .confirmationDialog(S.deleteModelsTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(S.deleteModelsTitle, role: .destructive) { actions.deleteModels() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(S.deleteModelsConfirm)
        }
        .confirmationDialog(S.resetSettingsTitle, isPresented: $confirmReset, titleVisibility: .visible) {
            Button(S.resetSettingsTitle, role: .destructive) { actions.resetSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(S.resetSettingsConfirm)
        }
        .confirmationDialog(S.deleteAllConfirmTitle, isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button(S.deleteAllConfirmTitle, role: .destructive) { actions.deleteAllDictations() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(S.deleteAllConfirm)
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
            if state.history.canDeleteAll {
                Button(S.deleteAllTitle, role: .destructive) { confirmDeleteAll = true }
                if state.history.deleteAllFailed {
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        StatusGlyph(.attention)
                        SettingsLine(text: S.deleteAllFailed)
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
