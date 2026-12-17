import HaloUI
import SwiftUI

/// Read-only source text, selected at the citation's UTF-16 range.
struct CitedSourceText: View {
    let title: String
    let subtitle: String
    let label: String
    let text: String
    let range: Range<Int>
    @State private var editor = NoteEditorScrollView(readingStyle: ReadingStyle(), actions: .inert)

    private struct Content: Equatable {
        let label: String
        let text: String
        let range: Range<Int>
    }

    var body: some View {
        NoteEditorView(editor: editor)
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .task(id: Content(label: label, text: text, range: range)) {
                let source = editor.sourceView
                source.isEditable = false
                source.string = text
                source.setAccessibilityLabel(label)
                source.setSelectedRange(NSRange(range))
                await Task.yield()
                guard !Task.isCancelled else { return }
                editor.layoutSubtreeIfNeeded()
                editor.scroll(source, toOffset: range.lowerBound)
            }
            .onDisappear { editor.sourceView.string = "" }
    }
}
