import SwiftUI

/// What the Notes Settings pane shows (add-notes-editor D16, D19, D21): the daily note's title format with a live
/// preview, its template, the Open Today shortcut and how rich text pastes.
public struct NotesSettingsViewState: Sendable, Equatable {
    public struct Template: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// The format as typed; blank reads as the default.
    public var dailyTitleFormat: String
    /// Today's note title under the format, as the field is typed.
    public var dailyTitlePreview: String
    /// The chosen template, or nil for None. A template that is no longer listed reads as None.
    public var dailyTemplateID: String?
    public var templates: [Template]
    public var keepsFormatting: Bool

    public static let dailyTitle = "Daily notes"
    public static let titleFormatTitle = "Daily note title"
    public static let titleFormatPrompt = "YYYY-MM-DD"
    public static let templateTitle = "Daily note template"
    public static let noTemplate = "None"
    public static let shortcutTitle = "Open Today shortcut"
    public static let shortcutFootnote = "Opens today's note from any app."
    public static let dailyFooter =
        "Use YYYY, MM, DD, dddd, MMMM and the other date tokens. Today and links to a date open the same note."
    public static let pasteTitle = "Pasting"
    public static let keepFormattingTitle = "Keep formatting when pasting"
    public static let keepFormattingFootnote =
        "Headings, lists, links and tables from web pages become Markdown. Paste and Match Style always pastes plain text."

    /// "Today's note: 2026-12-07".
    public var previewLine: String { "Today's note: \(dailyTitlePreview)" }

    /// The picker's selection: the chosen template while it is listed, else None.
    public var shownTemplateID: String? {
        templates.contains { $0.id == dailyTemplateID } ? dailyTemplateID : nil
    }

    public init(
        dailyTitleFormat: String, dailyTitlePreview: String, dailyTemplateID: String?, templates: [Template],
        keepsFormatting: Bool
    ) {
        self.dailyTitleFormat = dailyTitleFormat
        self.dailyTitlePreview = dailyTitlePreview
        self.dailyTemplateID = dailyTemplateID
        self.templates = templates
        self.keepsFormatting = keepsFormatting
    }
}

public struct NotesSettingsActions: Sendable {
    public var setDailyTitleFormat: @MainActor @Sendable (String) -> Void
    /// A template id, or nil for None.
    public var setDailyTemplate: @MainActor @Sendable (String?) -> Void
    public var setKeepsFormatting: @MainActor @Sendable (Bool) -> Void

    public init(
        setDailyTitleFormat: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setDailyTemplate: @escaping @MainActor @Sendable (String?) -> Void = { _ in },
        setKeepsFormatting: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }
    ) {
        self.setDailyTitleFormat = setDailyTitleFormat
        self.setDailyTemplate = setDailyTemplate
        self.setKeepsFormatting = setKeepsFormatting
    }
}

/// The Notes Settings pane. The Open Today recorder comes from `recorder`, which the App injects, so `HaloUI` has no
/// package dependency on the shortcut recorder.
public struct NotesSettingsView: View {
    private typealias S = NotesSettingsViewState

    private let state: NotesSettingsViewState
    private let actions: NotesSettingsActions
    private let recorder: @MainActor () -> AnyView

    public init(
        state: NotesSettingsViewState, actions: NotesSettingsActions, recorder: @escaping @MainActor () -> AnyView
    ) {
        self.state = state
        self.actions = actions
        self.recorder = recorder
    }

    public var body: some View {
        SettingsPane {
            Section {
                TextField(
                    S.titleFormatTitle, text: binding(state.dailyTitleFormat, actions.setDailyTitleFormat),
                    prompt: Text(S.titleFormatPrompt))
                Text(state.previewLine)
                    .haloTextStyle(HaloTokens.Typography.monoCode)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .accessibilityLabel(state.previewLine)
                Picker(S.templateTitle, selection: binding(state.shownTemplateID, actions.setDailyTemplate)) {
                    Text(S.noTemplate).tag(String?.none)
                    ForEach(state.templates) { Text($0.title).tag(Optional($0.id)) }
                }
                LabeledContent {
                    recorder()
                } label: {
                    Text(S.shortcutTitle)
                    Text(S.shortcutFootnote).foregroundStyle(HaloTokens.Color.ink2.color)
                }
            } header: {
                Text(S.dailyTitle)
            } footer: {
                SettingsLine(text: S.dailyFooter)
            }
            Section(S.pasteTitle) {
                Toggle(isOn: binding(state.keepsFormatting, actions.setKeepsFormatting)) {
                    Text(S.keepFormattingTitle)
                    Text(S.keepFormattingFootnote).foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
        }
    }
}
