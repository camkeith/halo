import HaloUI
import SwiftUI

/// Read-only source text, selected at the citation's UTF-16 range.
struct CitedSourceText: View {
    let title: String
    let subtitle: String
    let label: String
    let text: String
    let range: Range<Int>
    var showsHeading = false
    @Environment(\.graphPresentationAccess) private var access
    @State private var editor = NoteEditorScrollView(readingStyle: ReadingStyle(), actions: .inert)

    private struct Content: Equatable {
        let label: String
        let text: String
        let range: Range<Int>
    }

    var body: some View {
        let access = self.access
        Group {
            if showsHeading {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                        Text(title).haloTextStyle(HaloTokens.Typography.headline).accessibilityAddTraits(.isHeader)
                        Text(subtitle).foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                    .padding(HaloTokens.Spacing.xl2)
                    NoteEditorView(editor: editor)
                }
            } else {
                NoteEditorView(editor: editor)
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .task(id: Content(label: label, text: text, range: range)) {
            guard access?.isCurrent != false else { return }
            let source = editor.sourceView
            source.isEditable = false
            source.string = text
            source.setAccessibilityLabel(label)
            source.setSelectedRange(NSRange(range))
            await Task.yield()
            guard !Task.isCancelled, access?.isCurrent != false else { return }
            editor.layoutSubtreeIfNeeded()
            editor.scroll(source, toOffset: range.lowerBound)
        }
        .onDisappear { editor.sourceView.string = "" }
    }
}
