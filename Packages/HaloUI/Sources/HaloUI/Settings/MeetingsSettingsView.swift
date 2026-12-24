import HaloCore
import SwiftUI

/// Settings › Meetings (add-meeting-capture D17, DESIGN.md Settings "Meetings"): the record shortcut, the three
/// switches, the Meeting audio and Calendar rows, Set Up Meetings… and the meeting models' ledger.
public struct MeetingsSettingsViewState: Sendable, Equatable {
    /// A permission row: words, status and at most one action.
    public struct Permission: Sendable, Equatable {
        public var words: String
        public var status: HealthStatus
        public var action: Action?

        public init(words: String, status: HealthStatus, action: Action?) {
            self.words = words
            self.status = status
            self.action = action
        }
    }

    public enum Action: Sendable, Equatable {
        /// Opens Set Up Meetings… on the Meeting audio row.
        case turnOn
        case allow
        case openSettings

        public var title: String {
            switch self {
            case .turnOn: "Turn On"
            case .allow: "Allow"
            case .openSettings: "Open System Settings"
            }
        }
    }

    public var askWhenCallStarts: Bool
    public var recognizeCallsFromCalendar: Bool
    public var captureAllAppAudio: Bool
    public var autoStopSilence: Bool
    public var consentReminder: Bool
    /// Tell speakers apart in new meetings (add-meeting-speakers D11).
    public var separateSpeakers: Bool
    /// The live captions card while recording (add-notch-meetings D13).
    public var showsLiveCaptions: Bool
    public var summarizes: Bool
    /// What the summaries switch needs, when this Mac writes none now.
    public var summaryNote: String?
    public var template: String
    public var templates: [MeetingSummaryViewState.Template]
    public var meetingAudio: Permission
    public var calendar: Permission
    public var models: [MeetingModelRow]

    public init(
        askWhenCallStarts: Bool, autoStopSilence: Bool, consentReminder: Bool, separateSpeakers: Bool = true,
        showsLiveCaptions: Bool = false, summarizes: Bool = true,
        summaryNote: String? = nil,
        template: String = "general", templates: [MeetingSummaryViewState.Template] = [], meetingAudio: Permission,
        calendar: Permission, models: [MeetingModelRow], captureAllAppAudio: Bool = false,
        recognizeCallsFromCalendar: Bool = false
    ) {
        self.summarizes = summarizes
        self.summaryNote = summaryNote
        self.template = template
        self.templates = templates
        self.askWhenCallStarts = askWhenCallStarts
        self.recognizeCallsFromCalendar = recognizeCallsFromCalendar
        self.captureAllAppAudio = captureAllAppAudio
        self.autoStopSilence = autoStopSilence
        self.consentReminder = consentReminder
        self.separateSpeakers = separateSpeakers
        self.showsLiveCaptions = showsLiveCaptions
        self.meetingAudio = meetingAudio
        self.calendar = calendar
        self.models = models
    }

    public static let recordingTitle = "Recording"
    public static let shortcutTitle = "Record meeting"
    public static let markTitle = "Mark moment"
    public static let markFooter = "Works while a meeting records. Other apps keep this shortcut the rest of the time."
    public static let askTitle = "Ask to record when a call starts"
    public static let askFooter =
        "Halo notices when a call app starts using the mic and asks first. It never records on its own."
    public static let calendarDetectionTitle = "Use Calendar to recognize calls"
    public static let calendarDetectionFooter =
        "If an unfamiliar app uses the microphone, Halo can check your upcoming Calendar events for a call link."
    public static let silenceTitle = "Stop after 15 minutes without speech"
    public static let silenceNeedsModel = "Needs the voice detector (1 MB)."
    public static let reminderTitle = "Remind me to tell people I'm recording"
    public static let speakersTitle = "Tell speakers apart"
    public static let speakersFooter =
        "In new meetings, Halo compares the voices on this Mac and keeps nothing it compared."
    public static let captionsTitle = "Show live captions while recording"
    public static let captionsFooter =
        "The last words said, in a small card by the notch or the floating bar. Anyone you share your screen with "
        + "may see it. Hide While Presenting hides it."
    public static let speakersNeedsModel = "Needs the speaker model (22 MB)."
    /// The speaker model's id in the ledger.
    public static let speakerModelID = ModelRegistry.speakerSeparation.id
    public static let summariesTitle = "Summaries"
    public static let summarizesTitle = "Summarize meetings when they end"
    public static let summarizesFooter =
        "Written on this Mac by the language model in Models. Dictation always goes first."
    public static let templateTitle = "Template"
    public static let permissionsTitle = "Permissions"
    public static let meetingAudioTitle = "Meeting audio"
    public static let allAppAudioTitle = "Include audio from all apps"
    public static let allAppAudioFooter =
        "New online meetings can include unrelated audio such as music and notifications. "
        + "With this off, Halo captures audio from the identified call app, including other tabs in that browser."
    public static let calendarTitle = "Calendar"
    public static let setUpTitle = "Set Up Meetings…"
    public static let modelsTitle = "Meeting models"
    public static let modelsFooter = "Downloads from huggingface.co. Meetings record without them."
    /// The voice detector's id in the ledger.
    public static let voiceDetectorID = "silero-vad-coreml"

    /// While the voice detector is missing, the silence switch says what it waits for instead of doing nothing.
    public var silenceFootnote: String? {
        models.first { $0.id == Self.voiceDetectorID }.flatMap { $0.isReady ? nil : Self.silenceNeedsModel }
    }

    /// The footnote as VoiceOver and the spec read it: "Needs the voice detector (1 MB). Download".
    public var silenceFootnoteLine: String? { silenceFootnote.map { "\($0) \(MeetingModelRow.download)" } }

    /// While the speaker model is missing, the speakers switch says what it waits for.
    public var speakersFootnote: String? {
        models.first { $0.id == Self.speakerModelID }.flatMap { $0.isReady ? nil : Self.speakersNeedsModel }
    }

    public var speakersFootnoteLine: String? { speakersFootnote.map { "\($0) \(MeetingModelRow.download)" } }
}

public struct MeetingsSettingsActions: Sendable {
    public var setAskWhenCallStarts: @MainActor @Sendable (Bool) -> Void
    public var setRecognizeCallsFromCalendar: @MainActor @Sendable (Bool) -> Void
    public var setCaptureAllAppAudio: @MainActor @Sendable (Bool) -> Void
    public var setAutoStopSilence: @MainActor @Sendable (Bool) -> Void
    public var setConsentReminder: @MainActor @Sendable (Bool) -> Void
    public var setSeparateSpeakers: @MainActor @Sendable (Bool) -> Void
    public var setShowsLiveCaptions: @MainActor @Sendable (Bool) -> Void
    public var setSummarizes: @MainActor @Sendable (Bool) -> Void
    public var setTemplate: @MainActor @Sendable (String) -> Void
    public var meetingAudio: @MainActor @Sendable (MeetingsSettingsViewState.Action) -> Void
    public var calendar: @MainActor @Sendable (MeetingsSettingsViewState.Action) -> Void
    public var setUp: @MainActor @Sendable () -> Void
    public var download: @MainActor @Sendable (String) -> Void

    public init(
        setAskWhenCallStarts: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setRecognizeCallsFromCalendar: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setCaptureAllAppAudio: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setAutoStopSilence: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setConsentReminder: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setSeparateSpeakers: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setShowsLiveCaptions: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setSummarizes: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setTemplate: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        meetingAudio: @escaping @MainActor @Sendable (MeetingsSettingsViewState.Action) -> Void = { _ in },
        calendar: @escaping @MainActor @Sendable (MeetingsSettingsViewState.Action) -> Void = { _ in },
        setUp: @escaping @MainActor @Sendable () -> Void = {},
        download: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.setAskWhenCallStarts = setAskWhenCallStarts
        self.setRecognizeCallsFromCalendar = setRecognizeCallsFromCalendar
        self.setCaptureAllAppAudio = setCaptureAllAppAudio
        self.setAutoStopSilence = setAutoStopSilence
        self.setConsentReminder = setConsentReminder
        self.setSeparateSpeakers = setSeparateSpeakers
        self.setShowsLiveCaptions = setShowsLiveCaptions
        self.setSummarizes = setSummarizes
        self.setTemplate = setTemplate
        self.meetingAudio = meetingAudio
        self.calendar = calendar
        self.setUp = setUp
        self.download = download
    }
}

public struct MeetingsSettingsView: View {
    private typealias S = MeetingsSettingsViewState

    private let state: MeetingsSettingsViewState
    private let actions: MeetingsSettingsActions
    private let recorder: @MainActor () -> AnyView
    private let markRecorder: @MainActor () -> AnyView

    /// `recorder` and `markRecorder` are the Record meeting and Mark moment shortcut recorders (HaloPlatform's
    /// `ShortcutRecorder`).
    public init(
        state: MeetingsSettingsViewState, actions: MeetingsSettingsActions,
        recorder: @escaping @MainActor () -> AnyView, markRecorder: @escaping @MainActor () -> AnyView
    ) {
        self.state = state
        self.actions = actions
        self.recorder = recorder
        self.markRecorder = markRecorder
    }

    public var body: some View {
        SettingsPane {
            Section {
                LabeledContent(S.shortcutTitle) { recorder() }
                LabeledContent {
                    markRecorder()
                } label: {
                    Text(S.markTitle)
                    Text(S.markFooter).foregroundStyle(HaloTokens.Color.ink2.color)
                }
                Toggle(isOn: binding(state.askWhenCallStarts, actions.setAskWhenCallStarts)) {
                    Text(S.askTitle)
                    Text(S.askFooter).foregroundStyle(HaloTokens.Color.ink2.color)
                }
                Toggle(isOn: binding(state.recognizeCallsFromCalendar, actions.setRecognizeCallsFromCalendar)) {
                    Text(S.calendarDetectionTitle)
                    Text(S.calendarDetectionFooter).foregroundStyle(HaloTokens.Color.ink2.color)
                }
                .disabled(!state.askWhenCallStarts)
                Toggle(S.silenceTitle, isOn: binding(state.autoStopSilence, actions.setAutoStopSilence))
                // The footnote and its Download share one row, so the button never sits alone.
                if let footnote = state.silenceFootnote {
                    SettingsActionLine(text: footnote, title: MeetingModelRow.download) {
                        actions.download(S.voiceDetectorID)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(state.silenceFootnoteLine ?? MeetingModelRow.download)
                    .accessibilityHint(MeetingModelRow.source)
                }
                Toggle(S.reminderTitle, isOn: binding(state.consentReminder, actions.setConsentReminder))
                Toggle(isOn: binding(state.separateSpeakers, actions.setSeparateSpeakers)) {
                    Text(S.speakersTitle)
                    Text(S.speakersFooter).foregroundStyle(HaloTokens.Color.ink2.color)
                }
                if let footnote = state.speakersFootnote {
                    SettingsActionLine(text: footnote, title: MeetingModelRow.download) {
                        actions.download(S.speakerModelID)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(state.speakersFootnoteLine ?? MeetingModelRow.download)
                    .accessibilityHint(MeetingModelRow.source)
                }
                Toggle(isOn: binding(state.showsLiveCaptions, actions.setShowsLiveCaptions)) {
                    Text(S.captionsTitle)
                    Text(S.captionsFooter).foregroundStyle(HaloTokens.Color.ink2.color)
                }
            } header: {
                Text(S.recordingTitle)
            }
            Section {
                Toggle(isOn: binding(state.summarizes, actions.setSummarizes)) {
                    Text(S.summarizesTitle)
                    Text(state.summaryNote ?? S.summarizesFooter)
                }
                Picker(S.templateTitle, selection: binding(state.template, actions.setTemplate)) {
                    ForEach(state.templates) { Text($0.title).tag($0.id) }
                }
            } header: {
                Text(S.summariesTitle)
            }
            Section {
                permission(S.meetingAudioTitle, state.meetingAudio, perform: actions.meetingAudio)
                Toggle(isOn: binding(state.captureAllAppAudio, actions.setCaptureAllAppAudio)) {
                    Text(S.allAppAudioTitle)
                    Text(S.allAppAudioFooter).foregroundStyle(HaloTokens.Color.ink2.color)
                }
                permission(S.calendarTitle, state.calendar, perform: actions.calendar)
                Button(S.setUpTitle) { actions.setUp() }
            } header: {
                Text(S.permissionsTitle)
            }
            Section {
                ForEach(state.models) { model in
                    MeetingModelRowView(row: model, download: actions.download)
                }
            } header: {
                Text(S.modelsTitle)
            } footer: {
                SettingsLine(text: S.modelsFooter)
            }
        }
    }

    private func permission(
        _ name: String, _ row: S.Permission, perform: @escaping @MainActor @Sendable (S.Action) -> Void
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            StatusGlyph(row.status)
            Text(name)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Spacer(minLength: HaloTokens.Spacing.sm)
            Text(row.words)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            if let action = row.action {
                Button(action.title) { perform(action) }
            }
        }
    }
}
