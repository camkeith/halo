import HaloCore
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
        /// How many dictations the last Delete All Dictations moved to Trash, while its Undo is offered; nil
        /// otherwise (add-trash-everywhere D8).
        public var movedToTrash: Int?

        public var deletionWarning: String? {
            switch deletion {
            case .finished: nil
            case .failed: "Couldn't delete your dictations. They are still on this Mac."
            case .cleanupIncomplete: DictationsCopy.deleteCleanupIncomplete
            }
        }

        public init(
            keep: String, audio: String, audioChoices: [String], confirmation: String? = nil, canDeleteAll: Bool = true,
            deletion: DictationDeletion = .finished, needsLibrary: Bool = false, movedToTrash: Int? = nil
        ) {
            self.keep = keep
            self.audio = audio
            self.audioChoices = audioChoices
            self.confirmation = confirmation
            self.canDeleteAll = canDeleteAll
            self.deletion = deletion
            self.needsLibrary = needsLibrary
            self.movedToTrash = movedToTrash
        }

        /// 30 days (synthesis section 11), audio for 7 days, every audio choice offered.
        public static let defaults = History(
            keep: defaultKeep, audio: defaultAudio, audioChoices: audioOptions.map(\.id))
    }

    /// The "Meetings" section (add-meeting-capture D17): Keep my meeting audio (the Me track) and Keep call audio
    /// (the Others track) by id, the shortening question while one is open, and Delete All Meeting Audio.
    public struct Meetings: Sendable, Equatable {
        public var keepAudio: String
        public var keepOthersAudio: String
        public var confirmation: String?
        /// The library is open, so Delete All Meeting Audio can act; the button is absent otherwise.
        public var canDeleteAll: Bool
        public var deleteAllFailed: Bool

        public init(
            keepAudio: String, keepOthersAudio: String = "sevenDays", confirmation: String? = nil,
            canDeleteAll: Bool = true, deleteAllFailed: Bool = false
        ) {
            self.keepAudio = keepAudio
            self.keepOthersAudio = keepOthersAudio
            self.confirmation = confirmation
            self.canDeleteAll = canDeleteAll
            self.deleteAllFailed = deleteAllFailed
        }

        /// My side 30 days, the call 7 days (owner decision 2026-12-07).
        public static let defaults = Meetings(keepAudio: "thirtyDays", keepOthersAudio: "sevenDays")
    }

    /// The Graph's line under On this Mac (add-graph-view D5): what it keeps, and Reset Pinned Positions with its
    /// result in this pane.
    public struct GraphPositions: Sendable, Equatable {
        public enum Outcome: Sendable, Equatable {
            /// The number of positions unpinned, with an Undo when there were any.
            case unpinned(Int)
            case undone, failed, undoFailed
        }

        /// The library is open, so Reset Pinned Positions can act; the button is absent otherwise.
        public var canReset: Bool
        public var outcome: Outcome?

        public init(canReset: Bool, outcome: Outcome? = nil) {
            self.canReset = canReset
            self.outcome = outcome
        }

        public var canUndo: Bool {
            if case .unpinned(let count) = outcome { count > 0 } else { false }
        }

        public var needsAttention: Bool { outcome == .failed || outcome == .undoFailed }

        public var words: String? {
            switch outcome {
            case nil: nil
            case .unpinned(0): "No positions were pinned."
            case .unpinned(1): "Unpinned 1 position."
            case .unpinned(let count): "Unpinned \(count) positions."
            case .undone: "The pinned positions are back."
            case .failed: "Couldn't reset the pinned positions. They are unchanged."
            case .undoFailed: "Couldn't put the pinned positions back."
            }
        }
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

    /// Names found in notes and finished meetings, offered in People, Graph and Inbox (add-knowledge-graph).
    public var suggestsNames = true

    public static let suggestsNamesTitle = "Suggest people and companies"
    public static let suggestsNamesLine =
        "Halo looks for names in your notes and finished meetings, on this Mac. Nothing is added until you choose it. "
        + "Turning this off erases the suggestions and keeps everyone you added."
    public static let textServicesTitle = "Allow Writing Tools, Look Up, Translate and Services in Halo's text"
    public static let textServicesLine =
        "Apple's text services can send text to Apple. Halo turns them off in its own text unless you allow them."
    public var meetings: Meetings
    /// Nil in a build without the Graph.
    public var graph: GraphPositions?

    /// The policy's own words for what the Graph keeps (docs/legal/privacy.md).
    public static let graphLine =
        "The positions you pin in the Graph and the views you save are kept in your encrypted library."
    public static let resetGraphTitle = "Reset Pinned Positions…"
    public static let resetGraphConfirmTitle = "Reset Pinned Positions"
    public static let resetGraphConfirm =
        "Halo unpins every item in the Graph and arranges it again. It keeps the old positions in your library so "
        + "that you can undo this. Your saved views, notes, people and their connections stay."

    public static let statement = "Everything stays on this Mac."
    public static let statementDetail =
        "Halo has no account and no telemetry. Recordings, transcripts and settings stay on this Mac."
    public static let permissionsTitle = "Permissions"
    public static let leavesTitle = "Leaves this Mac"
    public static let offlineTitle = "Offline"
    public static let offlineDetail =
        "Stops model downloads and remote images in notes, and keeps what was already saved. Downloads paused by Offline resume only when you ask."
    public static let leavesDetail =
        "Model downloads. Halo downloads speech, cleanup, word boosting, search and meeting models from huggingface.co when "
        + "you choose Download or Re-download."
    public static let dataTitle = "On this Mac"
    /// What personalization keeps and what it reads (add-personalization D16, D18).
    public static let personalizationLine =
        HaloEdition.isAppStore
        ? "Dictionary, snippets and learned spellings are kept in your encrypted library."
        : "Dictionary, snippets and learned spellings are kept in your encrypted library. Names and text Halo reads on "
            + "screen are used for that dictation only; nothing read is kept unless it ends up in your dictated text."
    public static let deleteModelsTitle = "Delete Downloaded Models"
    public static let deleteModelsConfirm =
        "Delete every model Halo has downloaded? Dictation needs Parakeet Ultra, and you can download the models again later."
    /// Reset Settings, in Privacy and Advanced alike.
    public static let resetSettingsTitle = "Reset Settings"
    public static let resetSettingsConfirm =
        "Reset every Dictation setting (shortcuts, microphone, cleanup and learning included), the speech engine "
        + "choice, dictation history and Ask to their defaults? Web search turns off and its saved address and key "
        + "are removed. Your dictionary, snippets, chats and downloaded models stay, and Halo asks before deleting "
        + "any dictation or its audio."
    public static let policyTitle = "Privacy Policy"
    public static let termsTitle = "Terms of Service"

    public static let historyTitle = "Dictation history"
    public static let keepTitle = "Keep dictations"
    public static let audioTitle = "Keep dictation audio"
    public static let historyFooter =
        "Encrypted on this Mac. Deleted dictations wait in Trash for 30 days; erasing removes the text, its index and "
        + "its audio key."
    public static let deleteAllTitle = "Delete All Dictations…"
    public static let deleteAllConfirmTitle = "Delete All Dictations"
    public static let deleteAllConfirm =
        "Every dictation moves to the Trash with its audio, and Halo erases them in 30 days. Erase Immediately "
        + "removes them from this Mac now and can't be undone. Meetings and notes stay."
    /// The default choice: it can be undone (add-trash-everywhere D8).
    public static let deleteAllMoveToTrash = "Move to Trash"
    public static let deleteAllErase = "Erase Immediately"
    public static let undo = "Undo"

    /// "Moved 12 dictations to Trash. Halo erases them in 30 days."
    public static func movedToTrash(_ count: Int) -> String {
        let noun = count == 1 ? "1 dictation" : "\(count) dictations"
        return "Moved \(noun) to Trash. Halo erases \(count == 1 ? "it" : "them") in 30 days."
    }
    public static let shortenConfirmTitle = "Delete Now"
    public static let needsLibrary =
        "Halo can't open its encrypted library right now, so it can't count what a shorter time would delete. "
        + "Your dictations and their audio keep their current times."

    public static let meetingsTitle = "Meetings"
    public static let meetingAudioTitle = "Keep my meeting audio"
    public static let othersAudioTitle = "Keep call audio"
    public static let othersAudioNote = "Other people's voices from the call."
    public static let meetingsFooter =
        "Encrypted on this Mac. Transcripts stay. These windows apply to deleted meetings in Trash too."
    public static let untilTranscribedNote =
        "Deletes a meeting's audio once its final transcript is written, so it can't be replayed or transcribed again."
    public static let deleteMeetingAudioTitle = "Delete All Meeting Audio…"
    public static let deleteMeetingAudioConfirmTitle = "Delete All Meeting Audio"
    public static let deleteMeetingAudioConfirm =
        "Delete the audio of every finished meeting from this Mac? Transcripts stay. This can't be undone."
    public static let deleteMeetingAudioFailed = "Couldn't delete the meeting audio. It is still on this Mac."

    /// Keep meeting audio, shortest to longest. Ids are `MeetingAudioRetention`'s raw values.
    public static let meetingAudioOptions: [Option] = [
        Option(id: "untilTranscribed", title: "Until transcribed"),
        Option(id: "sevenDays", title: "7 days"),
        Option(id: "thirtyDays", title: "30 days"),
        Option(id: "ninetyDays", title: "90 days"),
        Option(id: "forever", title: "Forever"),
    ]

    /// "Delete your audio of 3 meetings older than 7 days now? Transcripts stay." `track` is `me` or `others`
    /// ("the call audio").
    public static func shortenMeetingAudio(count: Int, window: String, track: String = "me") -> String {
        "Delete \(audioWords(track)) of \(count) \(count == 1 ? "meeting" : "meetings") older than \(window) now? "
            + "Transcripts stay."
    }

    /// Until transcribed erases the track's audio of every transcribed meeting.
    public static func shortenMeetingAudioUntilTranscribed(count: Int, track: String = "me") -> String {
        "Delete \(audioWords(track)) of \(count) transcribed \(count == 1 ? "meeting" : "meetings") now? "
            + "Transcripts stay."
    }

    private static func audioWords(_ track: String) -> String {
        track == "others" ? "the call audio" : "your audio"
    }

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
    public static let defaultAudio = "sevenDays"

    /// "Delete 12 dictations older than 7 days now?"
    public static func shortenDictations(count: Int, window: String) -> String {
        "Delete \(count) \(count == 1 ? "dictation" : "dictations") older than \(window) now?"
    }

    /// "Delete the audio of 12 dictations older than 24 hours now? The text stays."
    public static func shortenAudio(count: Int, window: String) -> String {
        "Delete the audio of \(count) \(count == 1 ? "dictation" : "dictations") older than \(window) now? The text stays."
    }

    /// Reset Settings when it would delete both: "Delete 3 dictations older than 30 days, and the audio of 5 more
    /// older than 7 days, now? The text of those 5 stays."
    public static func shortenDictationsAndAudio(
        count: Int, window: String, audioCount: Int, audioWindow: String
    ) -> String {
        "Delete \(count) \(count == 1 ? "dictation" : "dictations") older than \(window), and the audio of "
            + "\(audioCount) more older than \(audioWindow), now? The text of "
            + "\(audioCount == 1 ? "that one" : "those \(audioCount)") stays."
    }

    /// Until transcribed deletes the audio of every transcribed dictation.
    public static func shortenAudioUntilTranscribed(count: Int) -> String {
        "Delete the audio of \(count) transcribed \(count == 1 ? "dictation" : "dictations") now? The text stays."
    }

    /// The audio options the picker shows, in order.
    public var shownAudioOptions: [Option] {
        Self.audioOptions.filter { history.audioChoices.contains($0.id) }
    }

    public init(
        permissions: [Permission], hotkeyLine: String?, history: History = .defaults, meetings: Meetings = .defaults
    ) {
        self.permissions = permissions
        self.hotkeyLine = hotkeyLine
        self.history = history
        self.meetings = meetings
    }

    public static func make(
        _ input: PrivacySettingsInput, history: History = .defaults, meetings: Meetings = .defaults
    ) -> PrivacySettingsViewState {
        PrivacySettingsViewState(
            permissions: [
                Permission(
                    id: "microphone", name: "Microphone", words: input.microphoneWords,
                    status: input.microphoneStatus, actionTitle: "Open Microphone Settings"),
                Permission(
                    id: "typing", name: input.typingName, words: input.typingWords, status: input.typingStatus,
                    actionTitle: HaloEdition.isAppStore
                        ? "Open System Settings" : "Open \(input.typingName) Settings"),
                Permission(
                    id: "inputMonitoring", name: "Input Monitoring", words: input.inputMonitoringWords,
                    status: input.inputMonitoringStatus, actionTitle: "Open Input Monitoring Settings"),
            ],
            hotkeyLine: input.hotkeyLine,
            history: history,
            meetings: meetings
        )
    }
}

/// Permission words the App maps from a health report. Meeting audio and Calendar live in Settings › Meetings.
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
    /// Delete All Dictations, Move to Trash (the default).
    public var deleteAllDictations: @MainActor @Sendable () -> Void
    /// Delete All Dictations, Erase Immediately.
    public var eraseAllDictations: @MainActor @Sendable () -> Void
    /// Undo of the last Move to Trash from this pane.
    public var undoDeleteAll: @MainActor @Sendable () -> Void
    public var setTextServices: @MainActor @Sendable (Bool) -> Void
    public var setSuggestsNames: @MainActor @Sendable (Bool) -> Void
    /// Asks for a Keep my meeting audio window by id; the App applies it, or asks first when it would erase audio.
    public var setMeetingAudio: @MainActor @Sendable (String) -> Void
    /// The same for Keep call audio.
    public var setOthersMeetingAudio: @MainActor @Sendable (String) -> Void
    public var confirmMeetingChange: @MainActor @Sendable () -> Void
    public var cancelMeetingChange: @MainActor @Sendable () -> Void
    public var deleteAllMeetingAudio: @MainActor @Sendable () -> Void
    /// Reset Pinned Positions, after the pane's confirmation, and its Undo.
    public var resetGraphPositions: @MainActor @Sendable () -> Void
    public var undoGraphReset: @MainActor @Sendable () -> Void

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
        eraseAllDictations: @escaping @MainActor @Sendable () -> Void = {},
        undoDeleteAll: @escaping @MainActor @Sendable () -> Void = {},
        setTextServices: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setSuggestsNames: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setMeetingAudio: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setOthersMeetingAudio: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        confirmMeetingChange: @escaping @MainActor @Sendable () -> Void = {},
        cancelMeetingChange: @escaping @MainActor @Sendable () -> Void = {},
        deleteAllMeetingAudio: @escaping @MainActor @Sendable () -> Void = {},
        resetGraphPositions: @escaping @MainActor @Sendable () -> Void = {},
        undoGraphReset: @escaping @MainActor @Sendable () -> Void = {}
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
        self.eraseAllDictations = eraseAllDictations
        self.undoDeleteAll = undoDeleteAll
        self.setTextServices = setTextServices
        self.setSuggestsNames = setSuggestsNames
        self.setMeetingAudio = setMeetingAudio
        self.setOthersMeetingAudio = setOthersMeetingAudio
        self.confirmMeetingChange = confirmMeetingChange
        self.cancelMeetingChange = cancelMeetingChange
        self.deleteAllMeetingAudio = deleteAllMeetingAudio
        self.resetGraphPositions = resetGraphPositions
        self.undoGraphReset = undoGraphReset
    }
}

public struct PrivacySettingsView: View {
    private typealias S = PrivacySettingsViewState

    private let state: PrivacySettingsViewState
    private let actions: PrivacySettingsActions
    private static let meetingsSectionID = "privacy-meetings"

    private let offline: Binding<Bool>?
    private let askWebAvailable: Bool
    private let scrollToMeetings: Bool
    private let recoverySection: AnyView?
    private let memories: DeletionExtra?
    @State private var confirm: Confirm?

    public init(
        state: PrivacySettingsViewState, actions: PrivacySettingsActions, offline: Binding<Bool>? = nil,
        askWebAvailable: Bool = false, scrollToMeetings: Bool = false, recoverySection: AnyView? = nil,
        memories: DeletionExtra? = nil
    ) {
        self.state = state
        self.actions = actions
        self.offline = offline
        self.askWebAvailable = askWebAvailable
        self.scrollToMeetings = scrollToMeetings
        self.recoverySection = recoverySection
        self.memories = memories
    }

    private var offlineDetail: String {
        askWebAvailable
            ? S.offlineDetail + " Offline also cancels Ask web searches. Review a new query to search again."
            : S.offlineDetail
    }

    public var body: some View {
        if scrollToMeetings {
            ScrollViewReader { proxy in
                pane
                    .task {
                        // The grouped form estimates unmeasured row heights. Reposition once after they settle.
                        for _ in 0..<2 {
                            try? await Task.sleep(for: .milliseconds(300))
                            guard !Task.isCancelled else { return }
                            proxy.scrollTo(Self.meetingsSectionID, anchor: .top)
                        }
                    }
            }
        } else {
            pane
        }
    }

    private var pane: some View {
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
            if let recoverySection { recoverySection }
            history
            meetings
            Section {
                if let offline {
                    Toggle(S.offlineTitle, isOn: offline)
                        .accessibilityHint(offlineDetail)
                    SettingsLine(text: offlineDetail)
                }
                SettingsLine(text: S.leavesDetail)
                Toggle(isOn: binding(state.textServicesAllowed, actions.setTextServices)) {
                    Text(S.textServicesTitle)
                    Text(S.textServicesLine).foregroundStyle(HaloTokens.Color.ink2.color)
                }
                if askWebAvailable {
                    SettingsLine(text: "Ask web search sends the public query you approve to your chosen provider.")
                }
            } header: {
                Text(S.leavesTitle)
            }
            Section {
                Toggle(isOn: binding(state.suggestsNames, actions.setSuggestsNames)) {
                    Text(S.suggestsNamesTitle)
                    Text(S.suggestsNamesLine)
                }
                SettingsLine(text: S.personalizationLine)
                if let graph = state.graph { graphPositions(graph) }
                Button(S.policyTitle) { actions.openPolicy() }
                Button(S.termsTitle) { actions.openTerms() }
                Button(S.deleteModelsTitle, role: .destructive) { confirm = .deleteModels }
                Button(S.resetSettingsTitle, role: .destructive) { confirm = .resetSettings }
            } header: {
                Text(S.dataTitle)
            }
        }
        // Halo's own sheet, not the system dialog: its destructive button measured below 4.5:1 (#119).
        // Delete All Dictations offers Move to Trash as the primary choice and Erase Immediately beside it.
        .sheet(item: $confirm) { asked in
            HaloDestructiveConfirmation(
                title: asked.title, message: asked.message,
                confirmTitle: asked == .deleteAll ? S.deleteAllErase : asked.title,
                cancel: { confirm = nil },
                confirm: {
                    switch asked {
                    case .deleteModels: actions.deleteModels()
                    case .resetSettings: actions.resetSettings()
                    case .deleteAll: actions.eraseAllDictations()
                    case .deleteMeetingAudio: actions.deleteAllMeetingAudio()
                    case .resetGraph: actions.resetGraphPositions()
                    }
                    confirm = nil
                },
                alternative: trashAlternative(for: asked),
                extra: asked == .deleteAll ? memories : nil)
        }
        .sheet(isPresented: shortening) {
            if let question = state.history.confirmation {
                // The model clears the choice after the action. Dismissing first would send Cancel through the binding.
                HaloDestructiveConfirmation(
                    title: question, confirmTitle: S.shortenConfirmTitle,
                    cancel: actions.cancelHistoryChange, confirm: actions.confirmHistoryChange)
            }
        }
        .sheet(isPresented: shorteningMeetings) {
            if let question = state.meetings.confirmation {
                // Let the model clear its held choice. Dismissing first would send Cancel through the binding.
                HaloDestructiveConfirmation(
                    title: question, confirmTitle: S.shortenConfirmTitle,
                    cancel: actions.cancelMeetingChange, confirm: actions.confirmMeetingChange)
            }
        }
    }

    private func trashAlternative(for asked: Confirm) -> (title: String, action: @MainActor () -> Void)? {
        guard asked == .deleteAll else { return nil }
        return (
            S.deleteAllMoveToTrash,
            {
                actions.deleteAllDictations()
                confirm = nil
            }
        )
    }

    @ViewBuilder private func graphPositions(_ graph: S.GraphPositions) -> some View {
        SettingsLine(text: S.graphLine)
        if graph.canReset {
            Button(S.resetGraphTitle, role: .destructive) { confirm = .resetGraph }
            if let words = graph.words {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    if graph.needsAttention { StatusGlyph(.attention) }
                    SettingsLine(text: words)
                    if graph.canUndo {
                        Spacer(minLength: HaloTokens.Spacing.sm)
                        Button(S.undo) { actions.undoGraphReset() }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    }
                }
                .accessibilityElement(children: graph.canUndo ? .contain : .combine)
            }
        }
    }

    private var meetings: some View {
        Section {
            Picker(S.meetingAudioTitle, selection: binding(state.meetings.keepAudio, actions.setMeetingAudio)) {
                ForEach(S.meetingAudioOptions) { Text($0.title).tag($0.id) }
            }
            Picker(
                S.othersAudioTitle, selection: binding(state.meetings.keepOthersAudio, actions.setOthersMeetingAudio)
            ) {
                ForEach(S.meetingAudioOptions) { Text($0.title).tag($0.id) }
            }
            SettingsLine(text: S.othersAudioNote)
            if state.meetings.keepAudio == "untilTranscribed" || state.meetings.keepOthersAudio == "untilTranscribed" {
                SettingsLine(text: S.untilTranscribedNote)
            }
            if state.meetings.canDeleteAll {
                Button(S.deleteMeetingAudioTitle, role: .destructive) { confirm = .deleteMeetingAudio }
                if state.meetings.deleteAllFailed {
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        StatusGlyph(.attention)
                        SettingsLine(text: S.deleteMeetingAudioFailed)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Text(S.meetingsTitle)
        } footer: {
            SettingsLine(text: S.meetingsFooter)
        }
        .id(Self.meetingsSectionID)
    }

    private var shorteningMeetings: Binding<Bool> {
        let cancel = actions.cancelMeetingChange
        return Binding(
            get: { state.meetings.confirmation != nil },
            set: { presented in
                if !presented { Task { @MainActor in cancel() } }
            })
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
                } else if let moved = state.history.movedToTrash {
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        SettingsLine(text: S.movedToTrash(moved))
                        Spacer(minLength: HaloTokens.Spacing.sm)
                        Button(S.undo) { actions.undoDeleteAll() }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    }
                    .accessibilityElement(children: .contain)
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
        case deleteModels, resetSettings, deleteAll, deleteMeetingAudio, resetGraph

        var id: Self { self }

        var title: String {
            switch self {
            case .deleteModels: S.deleteModelsTitle
            case .resetSettings: S.resetSettingsTitle
            case .deleteAll: S.deleteAllConfirmTitle
            case .deleteMeetingAudio: S.deleteMeetingAudioConfirmTitle
            case .resetGraph: S.resetGraphConfirmTitle
            }
        }

        var message: String {
            switch self {
            case .deleteModels: S.deleteModelsConfirm
            case .resetSettings: S.resetSettingsConfirm
            case .deleteAll: S.deleteAllConfirm
            case .deleteMeetingAudio: S.deleteMeetingAudioConfirm
            case .resetGraph: S.resetGraphConfirm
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
