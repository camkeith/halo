import HaloCore
import SwiftUI

/// The Dictation pane's Writing style section (add-writing-styles-and-languages D6): one row per kind of writing with
/// its apps, its style in words and Edit…, which opens `WritingStyleSheet` from the pane. The rows dim with cleanup off,
/// because a style only applies while Halo cleans.
struct WritingStyleSection: View {
    private typealias S = WritingStyleRowsState

    let state: WritingStyleRowsState
    let edit: @MainActor (WritingKind) -> Void

    var body: some View {
        Section {
            ForEach(state.rows) { row in
                LabeledContent {
                    Button(S.editTitle) { edit(row.kind) }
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
