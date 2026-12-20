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
                CitedSourceText(
                    title: title ?? "Note",
                    subtitle: "Version from \(date.formatted(date: .abbreviated, time: .shortened))",
                    label: "Cited note version", text: text, range: range)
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
