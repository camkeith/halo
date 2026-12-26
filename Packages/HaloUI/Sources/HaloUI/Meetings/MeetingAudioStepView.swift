import SwiftUI

/// Where a meeting model is (add-meeting-capture D14, D17).
public enum MeetingModelPhase: Equatable, Sendable {
    case missing
    /// Fraction done, when known.
    case downloading(Double?)
    case ready(hallmark: String)
    case failed(String)
}

/// One meeting model in a ledger: the first-use window and Settings › Meetings share it.
public struct MeetingModelRow: Equatable, Sendable, Identifiable {
    public var id: String
    /// "Silero VAD"
    public var name: String
    /// "Finds speech for auto-stop"
    public var role: String
    /// "1 MB"
    public var size: String
    /// What waits for it: "Stop after silence waits for it."
    public var waitsFor: String
    public var phase: MeetingModelPhase

    public init(id: String, name: String, role: String, size: String, waitsFor: String, phase: MeetingModelPhase) {
        self.id = id
        self.name = name
        self.role = role
        self.size = size
        self.waitsFor = waitsFor
        self.phase = phase
    }

    public var isReady: Bool {
        if case .ready = phase { true } else { false }
    }

    public static let download = "Download"
    public static let source = "Downloads from huggingface.co"
}

/// The Meeting audio row (D14): it reads "Allowed" only after the self-probe heard Halo's own tone.
public enum MeetingAudioRowState: Equatable, Sendable {
    case notRequested
    /// The probe reads zeros; after 10 s the row adds the Don't Allow sentence and Open System Settings.
    case waiting(showsSettings: Bool)
    case granted
    case notGranted
    case skipped
}

/// The Calendar row (D13).
public enum MeetingCalendarRowState: Equatable, Sendable {
    case notRequested
    case granted
    case notGranted
    case skipped
}

/// A button on the first-use window's rows.
public enum MeetingSetupButton: Equatable, Sendable {
    case allowAudio
    case skipAudio
    case openAudioSettings
    case allowCalendar
    case skipCalendar
    case openCalendarSettings

    public var title: String {
        switch self {
        case .allowAudio, .allowCalendar: "Allow"
        case .skipAudio, .skipCalendar: "Not Now"
        case .openAudioSettings, .openCalendarSettings: "Open System Settings"
        }
    }
}

/// The first meeting use window (D14): consent first, then Meeting audio, Calendar and the meeting models while the
/// meeting records. From Settings › Meetings › Set Up Meetings… it shows everything on one page with Done.
public struct MeetingAudioStepState: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// A meeting is waiting for Continue.
        case firstUse
        /// Set Up Meetings… from Settings: no meeting starts.
        case setUp
    }

    public enum Phase: Equatable, Sendable {
        case consent
        case rows
    }

    public var mode: Mode
    public var phase: Phase
    public var audio: MeetingAudioRowState
    public var calendar: MeetingCalendarRowState
    public var models: [MeetingModelRow]

    public init(
        mode: Mode, phase: Phase, audio: MeetingAudioRowState, calendar: MeetingCalendarRowState,
        models: [MeetingModelRow]
    ) {
        self.mode = mode
        self.phase = phase
        self.audio = audio
        self.calendar = calendar
        self.models = models
    }

    public static let consent =
        "Halo records your microphone and the call's audio on this Mac. Some places require everyone's consent "
        + "before you record a call, including several US states. Let people know. If you download the speaker "
        + "model, Halo also tells people apart by their voices. Tell them that too."
    public static let consentHeadline = "Before you record"
    public static let rowsHeadline = "Hear the other side of calls"
    public static let rowsParagraph =
        "Halo is recording your side now. Allow Meeting audio to add audio when Halo can identify the call app."
    public static let setUpHeadline = "Set up meetings"
    public static let audioName = "Meeting audio"
    public static let audioDetail =
        "Capture audio from the call app. macOS asks for System Audio Recording."
    public static let dontAllowHint = "If you chose Don't Allow, turn on Halo in System Settings."
    public static let audioSettingsPath =
        "Privacy & Security \u{203A} Screen & System Audio Recording \u{203A} System Audio Recording Only"
    public static let calendarName = "Calendar"
    public static let calendarDetail =
        "Halo names meetings from your calendar and stops recording when the event ends. Your calendar stays on "
        + "this Mac."
    public static let calendarSettingsPath = "Privacy & Security \u{203A} Calendars"
    public static let modelsTitle = "Meeting models"
    public static let continueTitle = "Continue"
    public static let declineTitle = "Don't Record"
    public static let doneTitle = "Done"

    public var headline: String {
        switch (mode, phase) {
        case (.setUp, _): Self.setUpHeadline
        case (.firstUse, .consent): Self.consentHeadline
        case (.firstUse, .rows): Self.rowsHeadline
        }
    }

    public var paragraph: String {
        guard mode == .firstUse, phase == .rows else { return Self.consent }
        if audio == .granted {
            return "Meeting audio is allowed. You can review the remaining options or click Done."
        }
        return Self.rowsParagraph
    }

    /// The rows show after Continue, and at once from Settings.
    public var showsRows: Bool { mode == .setUp || phase == .rows }

    /// Continue starts the meeting; Done closes the window.
    public var primaryTitle: String { mode == .firstUse && phase == .consent ? Self.continueTitle : Self.doneTitle }

    /// Beside Continue: closes the window and records nothing (Escape too).
    public var declineButtonTitle: String? { mode == .firstUse && phase == .consent ? Self.declineTitle : nil }

    public var audioWords: String {
        switch audio {
        case .notRequested: "Not set up"
        case .waiting: "Waiting"
        case .granted: "Allowed"
        case .notGranted: "Not allowed"
        case .skipped: "Your side only"
        }
    }

    public var audioStatus: HealthStatus {
        switch audio {
        case .notRequested: .info
        case .waiting: .pending
        case .granted: .ready
        case .notGranted: .attention
        case .skipped: .info
        }
    }

    public var audioButtons: [MeetingSetupButton] {
        switch audio {
        case .notRequested: [.allowAudio, .skipAudio]
        case .waiting(let showsSettings): showsSettings ? [.openAudioSettings] : []
        case .granted: []
        case .notGranted: [.allowAudio, .openAudioSettings]
        case .skipped: [.allowAudio]
        }
    }

    /// The Don't Allow sentence and where the switch lives, once the probe has read zeros for 10 s or denied.
    public var audioHint: String? {
        switch audio {
        case .waiting(true), .notGranted: Self.dontAllowHint
        default: nil
        }
    }

    public var calendarWords: String {
        switch calendar {
        case .notRequested: "Not set up"
        case .granted: "Allowed"
        case .notGranted: "Not allowed"
        case .skipped: "Not now"
        }
    }

    public var calendarStatus: HealthStatus {
        switch calendar {
        case .granted: .ready
        case .notGranted: .attention
        case .notRequested, .skipped: .info
        }
    }

    public var calendarButtons: [MeetingSetupButton] {
        switch calendar {
        case .notRequested: [.allowCalendar, .skipCalendar]
        case .granted: []
        case .notGranted: [.openCalendarSettings]
        case .skipped: [.allowCalendar]
        }
    }

    /// The models ledger shows only while a meeting model is missing.
    public var showsModels: Bool { models.contains { !$0.isReady } }
}

public struct MeetingAudioStepActions: Sendable {
    /// Continue on the consent page, or Done.
    public var primary: @MainActor @Sendable () -> Void
    /// Don't Record on the consent page.
    public var decline: @MainActor @Sendable () -> Void
    public var perform: @MainActor @Sendable (MeetingSetupButton) -> Void
    public var download: @MainActor @Sendable (String) -> Void

    public init(
        primary: @escaping @MainActor @Sendable () -> Void = {},
        decline: @escaping @MainActor @Sendable () -> Void = {},
        perform: @escaping @MainActor @Sendable (MeetingSetupButton) -> Void = { _ in },
        download: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.primary = primary
        self.decline = decline
        self.perform = perform
        self.download = download
    }
}

/// The first-use window's content in the onboarding plate language: the Lydite plate with the thick mark leading,
/// then a column with an Archivo headline, one paragraph, the rows and the primary action pinned below.
public struct MeetingAudioStepView: View {
    private typealias S = MeetingAudioStepState

    private let state: MeetingAudioStepState
    private let actions: MeetingAudioStepActions

    public static let windowSize = CGSize(width: 720, height: 580)
    static let plateWidth: CGFloat = 200

    public init(state: MeetingAudioStepState, actions: MeetingAudioStepActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        HStack(spacing: 0) {
            MeetingSetupPlate()
                .frame(width: Self.plateWidth)
            ScrollView {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
                    Text(state.headline)
                        .haloTextStyle(HaloTokens.Typography.titleEmpty)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(state.paragraph)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if state.showsRows {
                        rows
                    }
                }
                .padding(.horizontal, HaloTokens.Spacing.xl3)
                .padding(.top, 52)
                .padding(.bottom, HaloTokens.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Spacer()
                    if let decline = state.declineButtonTitle {
                        Button(decline) { actions.decline() }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .large))
                            .keyboardShortcut(.cancelAction)
                    }
                    Button(state.primaryTitle) { actions.primary() }
                        .buttonStyle(HaloButtonStyle(.primary, size: .large))
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, HaloTokens.Spacing.xl3)
                .padding(.top, HaloTokens.Spacing.md)
                .padding(.bottom, HaloTokens.Spacing.xl2)
                .background(HaloTokens.Color.ground.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .ignoresSafeArea()
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            SetupRow(
                name: S.audioName, detail: S.audioDetail, words: state.audioWords, status: state.audioStatus,
                hint: state.audioHint, path: state.audioHint == nil ? nil : S.audioSettingsPath,
                buttons: state.audioButtons, perform: actions.perform)
            SetupRow(
                name: S.calendarName, detail: S.calendarDetail, words: state.calendarWords,
                status: state.calendarStatus, hint: nil,
                path: state.calendar == .notGranted ? S.calendarSettingsPath : nil, buttons: state.calendarButtons,
                perform: actions.perform)
            if state.showsModels {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    Text(S.modelsTitle)
                        .haloTextStyle(HaloTokens.Typography.headline)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    ForEach(state.models) { model in
                        MeetingModelRowView(row: model, download: actions.download)
                    }
                }
            }
        }
        .padding(.top, HaloTokens.Spacing.xs)
    }
}

/// The leading plate: Lydite stone with its grain and the thick glossy mark, as onboarding's plate.
private struct MeetingSetupPlate: View {
    @MainActor private static let mark = HaloBrand.glossyMark

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            if let mark = Self.mark {
                Image(nsImage: mark)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                    .padding(.top, HaloTokens.Spacing.xl)
            }
            Spacer()
        }
        .padding([.horizontal, .bottom], HaloTokens.Spacing.xl2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                shape.fill(HaloTokens.Color.surface.color)
                GrainView().clipShape(shape)
            }
        }
        .padding([.leading, .bottom], HaloTokens.Spacing.md)
        .padding(.top, 28 + HaloTokens.Spacing.md)
        .environment(\.colorScheme, .dark)
    }
}

private struct SetupRow: View {
    let name: String
    let detail: String
    let words: String
    let status: HealthStatus
    let hint: String?
    let path: String?
    let buttons: [MeetingSetupButton]
    let perform: @MainActor @Sendable (MeetingSetupButton) -> Void

    /// The title's leading edge: the status glyph's 16 pt frame and the spacing after it.
    private static let indent: CGFloat = 16 + HaloTokens.Spacing.sm

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                StatusGlyph(status)
                Text(name)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Spacer(minLength: HaloTokens.Spacing.sm)
                Text(words)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            .accessibilityElement(children: .combine)
            Text(detail)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, Self.indent)
            if let hint {
                Text(hint)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Self.indent)
            }
            if let path {
                Text(path)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Self.indent)
            }
            if !buttons.isEmpty {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    ForEach(buttons, id: \.self) { button in
                        Button(button.title) { perform(button) }
                            .buttonStyle(
                                HaloButtonStyle(button == buttons.first ? .secondary : .plain, size: .small))
                    }
                }
                .padding(.leading, Self.indent)
                .padding(.top, HaloTokens.Spacing.xxs)
            }
        }
    }
}

/// One meeting model: name and role, size, Download with its source, progress, or the hallmark once installed.
struct MeetingModelRowView: View {
    let row: MeetingModelRow
    let download: @MainActor @Sendable (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    Text(row.name)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    Text(row.role)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: HaloTokens.Spacing.sm)
                Text(row.size)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                if case .missing = row.phase {
                    Button(MeetingModelRow.download) { download(row.id) }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                        .accessibilityHint(MeetingModelRow.source)
                } else if case .failed = row.phase {
                    Button("Try Again") { download(row.id) }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                        .accessibilityHint(MeetingModelRow.source)
                }
            }
            switch row.phase {
            case .missing:
                Text("\(row.waitsFor) \(MeetingModelRow.source)")
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .fixedSize(horizontal: false, vertical: true)
            case .downloading(let fraction):
                ProgressBar(fraction: fraction ?? 0)
            case .ready(let hallmark):
                HallmarkView(text: hallmark)
            case .failed(let message):
                Text(message)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
