import HaloCore
import SwiftUI

/// The Dictation pane's Writing style section (add-writing-styles-and-languages D6): one row per kind of writing with
/// its apps, its style in words and Edit…, which opens `WritingStyleSheet`. The rows dim with cleanup off, because a
/// style only applies while Halo cleans. The app icons come from `appIcon`, which the App injects, so `HaloUI` reads
/// no workspace.
struct WritingStyleSection: View {
    private typealias S = WritingStyleRowsState

    let state: WritingStyleRowsState
    let actions: DictationSettingsActions
    let appIcon: @MainActor (String) -> Image
    /// The kind whose sheet opens as the pane appears, for the learning notice's Show.
    let opening: WritingKind?

    @State private var editing: WritingKind?

    var body: some View {
        Section {
            ForEach(state.rows) { row in
                LabeledContent {
                    Button(S.editTitle) { editing = row.kind }
                        .disabled(!state.enabled)
                } label: {
                    dimmed(Text(row.title))
                    if let apps = row.appsLine { line(apps) }
                    line(row.summary)
                    ForEach(row.learned) { learned in line(learned.line) }
                }
            }
            if let language = state.languageLine { line(language) }
        } header: {
            Text(S.title)
        } footer: {
            SettingsLine(text: S.footnote)
        }
        .id(S.sectionID)
        .sheet(item: $editing) { kind in
            WritingStyleSheet(
                row: state.row(kind) ?? WritingStyleRowsState.Row(kind: kind), actions: actions, appIcon: appIcon,
                close: { editing = nil })
        }
        .task {
            if let opening, state.row(opening) != nil { editing = opening }
        }
    }

    /// A grouped form does not dim a disabled row's title, so a row without effect dims it itself.
    private func dimmed(_ text: Text) -> Text {
        state.enabled ? text : text.foregroundStyle(HaloTokens.Color.ink3.color)
    }

    /// A row's second and later lines, never brighter than its title.
    private func line(_ text: String) -> Text {
        Text(text).foregroundStyle((state.enabled ? HaloTokens.Color.ink2 : HaloTokens.Color.ink3).color)
    }
}
