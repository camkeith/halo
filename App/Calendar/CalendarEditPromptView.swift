import HaloUI
import SwiftUI

/// The words and buttons of one question (add-calendar-editing D3, D10). No question names the event or a person.
nonisolated struct CalendarEditQuestion: Equatable {
    struct Choice: Equatable {
        var title: String
        var answer: CalendarEditAnswer
        var destructive = false
        var primary = false
    }

    var title: String
    var message: String?
    var choices: [Choice]

    static let invited = "People invited to this event may get an update."
    static let cannotUndo = "This can't be undone in Halo."

    init(_ prompt: CalendarEditPrompt) {
        switch prompt {
        case .consent:
            title = "Let Halo change your calendar?"
            message =
                "Halo saves the events you add, change or delete to the calendar you choose. That calendar's "
                + "account, such as iCloud or Google, then syncs them. People invited to an event may get an update."
            choices = [
                Choice(title: "Not Now", answer: .cancel),
                Choice(title: "Allow Changes", answer: .confirm, primary: true),
            ]
        case .changeRepeating(let first, let guests, let seriesOnly):
            title =
                seriesOnly
                ? "This change applies to the repeating event."
                : "Change only this event, or this and all future events?"
            let lines = [first ? nil : Self.cannotUndo, guests ? Self.invited : nil].compactMap { $0 }
            message = lines.isEmpty ? nil : lines.joined(separator: " ")
            let future = first ? "All Events" : "All Future Events"
            choices = [Choice(title: "Cancel", answer: .cancel)]
            choices.append(Choice(title: future, answer: .futureEvents, primary: seriesOnly))
            if !seriesOnly { choices.append(Choice(title: "Only This Event", answer: .thisEvent, primary: true)) }
        case .deleteRepeating(let first, let guests):
            title = "Delete only this event, or this and all future events?"
            message = guests ? Self.invited : nil
            choices = [
                Choice(title: "Cancel", answer: .cancel),
                Choice(
                    title: first ? "Delete All Events" : "Delete All Future Events", answer: .futureEvents,
                    destructive: true),
                Choice(title: "Delete Only This Event", answer: .thisEvent, destructive: true),
            ]
        case .guests(let deleting):
            title = Self.invited
            message = nil
            choices = [
                Choice(title: "Cancel", answer: .cancel),
                Choice(
                    title: deleting ? "Delete Event" : "Save Changes", answer: .confirm, destructive: deleting,
                    primary: !deleting),
            ]
        }
    }
}

struct CalendarEditPromptView: View {
    let question: CalendarEditQuestion
    let answer: (CalendarEditAnswer) -> Void
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(question.title)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let message = question.message {
                Text(message)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Stacked, so three long titles never truncate.
            VStack(alignment: .trailing, spacing: HaloTokens.Spacing.sm) {
                ForEach(question.choices.reversed(), id: \.title) { choice in
                    button(choice)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .defaultFocus($cancelFocused, true)
        .frame(width: 320)
        .padding(HaloTokens.Spacing.xl2)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }

    @ViewBuilder private func button(_ choice: CalendarEditQuestion.Choice) -> some View {
        let button = Button(choice.title, role: choice.destructive ? .destructive : nil) { answer(choice.answer) }
        if choice.answer == .cancel {
            button
                .keyboardShortcut(.cancelAction)
                .buttonStyle(HaloButtonStyle(.secondary))
                .focused($cancelFocused)
        } else {
            button.buttonStyle(
                HaloButtonStyle(choice.destructive ? .destructive : choice.primary ? .primary : .secondary))
        }
    }
}
