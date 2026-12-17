import HaloData
import HaloUI
import SwiftUI

/// The opened route contains only a reply and citation number. The store supplies its current destination.
struct AskCitedSourceRoot<Meeting: View>: View {
    let session: AskSession
    let replyID: String
    let number: Int
    @ViewBuilder let meeting: (String, String) -> Meeting
    @State private var location: AskCitedLocation?
    @State private var loading = true

    var body: some View {
        Group {
            switch location {
            case .note(let title, let date, let text, let range):
                CitedNoteVersion(title: title, date: date, text: text, range: range)
            case .meeting(let id, let segment):
                meeting(id, segment)
            case nil:
                if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyStateView(title: "Source unavailable", sentence: "This citation can no longer be opened.")
                }
            }
        }
        .task {
            do {
                let updates = try await session.citedLocation(replyID: replyID, number: number)
                for try await value in updates {
                    guard !Task.isCancelled else { return }
                    location = value
                    loading = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                location = nil
                loading = false
            }
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }
}

private struct CitedNoteVersion: View {
    let title: String?
    let date: Date
    let text: String
    let range: Range<Int>
    @State private var editor = NoteEditorScrollView(readingStyle: ReadingStyle(), actions: .inert)

    var body: some View {
        NoteEditorView(editor: editor)
            .navigationTitle(title ?? "Note")
            .navigationSubtitle("Version from \(date.formatted(date: .abbreviated, time: .shortened))")
            .task {
                let source = editor.sourceView
                source.isEditable = false
                source.string = text
                source.setAccessibilityLabel("Cited note version")
                source.setSelectedRange(NSRange(range))
                await Task.yield()
                guard !Task.isCancelled else { return }
                editor.layoutSubtreeIfNeeded()
                editor.scroll(source, toOffset: range.lowerBound)
            }
    }
}
