import HaloCore
import SwiftUI

/// One thing the person menu of a speaker offers (add-meeting-speakers task 2.2).
enum MeetingPersonChoice: Equatable, Identifiable, Sendable {
    typealias Person = MeetingSpeakersSheetState.Person

    case me
    case notMe
    case person(Person)
    /// Nobody in People has the typed name.
    case add(String)
    case unlink(Person)

    var id: String {
        switch self {
        case .me: "me"
        case .notMe: "not-me"
        case .person(let person): "person:\(person.id)"
        case .add: "add"
        case .unlink: "unlink"
        }
    }

    /// The name isolated, so a name that mixes directions keeps the words around it in place.
    var title: String {
        switch self {
        case .me: MeetingSpeakerNames.me
        case .notMe: "Not Me"
        case .person(let person): MeetingSpeakerNames.isolated(person.name)
        case .add(let name): "Add \u{201C}\(MeetingSpeakerNames.isolated(name))\u{201D} to People"
        case .unlink(let person): "Unlink \(MeetingSpeakerNames.isolated(person.name))"
        }
    }

    /// What sets two people with one name apart.
    var hint: String? { if case .person(let person) = self { person.hint } else { nil } }

    /// The choices for `row` with `query` typed and `people` found: Me first in a meeting in person, then the people,
    /// then adding the typed name when nobody has it, then the way back. `people` is nil while nothing was read yet.
    static func choices(
        row: MeetingSpeakersSheetState.Row, query: String, people: [Person]?
    ) -> [MeetingPersonChoice] {
        var choices: [MeetingPersonChoice] = []
        if row.offersMe { choices.append(row.isMe ? .notMe : .me) }
        choices += (people ?? []).map(MeetingPersonChoice.person)
        if let people, let name = MeetingSpeakerNames.storedName(query),
            !people.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
        {
            choices.append(.add(name))
        }
        if let person = row.person { choices.append(.unlink(person)) }
        return choices
    }

    /// The choice Return takes before an arrow key moved it: the first match once something is typed.
    static func preferred(_ choices: [MeetingPersonChoice], query: String) -> MeetingPersonChoice.ID? {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return choices.first?.id }
        return
            (choices.first {
                switch $0 {
                case .person, .add: true
                default: false
                }
            } ?? choices.first)?.id
    }

    /// The correction the choice makes; nil when the speaker already is that person.
    func correction(for row: MeetingSpeakersSheetState.Row) -> MeetingSpeakerCorrection? {
        switch self {
        case .me: .isMe(speaker: row.id, true)
        case .notMe: .isMe(speaker: row.id, false)
        case .person(let person): row.person?.id == person.id ? nil : .link(speaker: row.id, person: person.id)
        case .add(let name): .add(speaker: row.id, name: name)
        case .unlink: .unlink(speaker: row.id)
        }
    }

    var refusal: String {
        if case .add = self {
            "Halo couldn\u{2019}t add this person. A name has up to 160 characters and no email address."
        } else {
            "Halo couldn\u{2019}t change this speaker. Try again."
        }
    }
}

/// The person menu of a speaker: a search field over People, moved through with the arrow keys and chosen with
/// Return. Everything in it is also a button, for the pointer and VoiceOver.
public struct MeetingPersonPicker: View {
    let row: MeetingSpeakersSheetState.Row
    let people: @MainActor @Sendable (String) async -> [MeetingPersonChoice.Person]?
    /// Closes the menu when it was made; false keeps it open with the reason.
    let choose: @MainActor (MeetingPersonChoice) async -> Bool
    @State private var query: String
    @State private var found: [MeetingPersonChoice.Person]?
    @State private var failed = false
    @State private var selection: MeetingPersonChoice.ID?
    @State private var choosing = false
    @State private var refusal: String?
    @FocusState private var isSearching: Bool

    static let placeholder = "Search People"
    static let nobody = "No one in People yet. Type a name to add one."
    static let unread = "Halo couldn\u{2019}t read People. Try again in a moment."

    /// `typed` is the name in the speaker's field, not saved yet.
    init(
        row: MeetingSpeakersSheetState.Row, typed: String,
        people: @escaping @MainActor @Sendable (String) async -> [MeetingPersonChoice.Person]?,
        choose: @escaping @MainActor (MeetingPersonChoice) async -> Bool
    ) {
        self.row = row
        self.people = people
        self.choose = choose
        _query = State(initialValue: typed)
    }

    /// The menu over fixed people (snapshot fixtures).
    public init(
        row: MeetingSpeakersSheetState.Row, typed: String, people: [MeetingSpeakersSheetState.Person]
    ) {
        self.init(row: row, typed: typed, people: { _ in people }, choose: { _ in true })
        _found = State(initialValue: people)
    }

    private var choices: [MeetingPersonChoice] { MeetingPersonChoice.choices(row: row, query: query, people: found) }
    private var selected: MeetingPersonChoice.ID? {
        let choices = choices
        return choices.contains { $0.id == selection }
            ? selection : MeetingPersonChoice.preferred(choices, query: query)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            TextField(Self.placeholder, text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isSearching)
                .onKeyPress(.upArrow) { step(-1) }
                .onKeyPress(.downArrow) { step(1) }
                .onSubmit { if let choice = choices.first(where: { $0.id == selected }) { take(choice) } }
                .accessibilityLabel("Search People for \(row.placeholder)")
            if failed {
                note(Self.unread)
            } else if found?.isEmpty == true, query.isEmpty {
                note(Self.nobody)
            }
            ViewThatFits(in: .vertical) {
                list
                ScrollView(.vertical) { list }
            }
            .frame(maxHeight: 240, alignment: .top)
            if let refusal {
                Text(refusal)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.warning.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 240, alignment: .leading)
        .padding(HaloTokens.Spacing.lg)
        .disabled(choosing)
        .onAppear { isSearching = true }
        .task(id: query) {
            // Typing asks once it rests; the first list comes at once.
            if found != nil { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let result = await people(query.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !Task.isCancelled else { return }
            failed = result == nil
            found = result ?? []
        }
        .onChange(of: query) {
            selection = nil
            refusal = nil
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(choices) { choice in
                Button {
                    take(choice)
                } label: {
                    ChoiceLabel(
                        choice: choice, isCurrent: isCurrent(choice), isSelected: choice.id == selected)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    ([choice.title] + [choice.hint].compactMap { $0 }).map(MeetingSpeakerNames.withoutIsolates)
                        .joined(separator: ", ")
                )
                .accessibilityAddTraits(isCurrent(choice) ? .isSelected : [])
            }
        }
    }

    private func isCurrent(_ choice: MeetingPersonChoice) -> Bool {
        if case .person(let person) = choice { person.id == row.person?.id } else { false }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func step(_ by: Int) -> KeyPress.Result {
        let choices = choices
        guard !choices.isEmpty else { return .ignored }
        let index = choices.firstIndex { $0.id == selected } ?? 0
        let choice = choices[min(max(index + by, 0), choices.count - 1)]
        selection = choice.id
        AccessibilityNotification.Announcement(MeetingSpeakerNames.withoutIsolates(choice.title)).post()
        return .handled
    }

    private func take(_ choice: MeetingPersonChoice) {
        guard !choosing else { return }
        choosing = true
        Task {
            if await !choose(choice) {
                refusal = choice.refusal
                AccessibilityNotification.Announcement(choice.refusal).post()
            }
            choosing = false
        }
    }

    private struct ChoiceLabel: View {
        let choice: MeetingPersonChoice
        let isCurrent: Bool
        let isSelected: Bool
        @State private var hovering = false

        var body: some View {
            HStack(spacing: HaloTokens.Spacing.xs) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(choice.title)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    if let hint = choice.hint {
                        Text(hint)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if isCurrent {
                    Image(systemName: "checkmark").foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .padding(.vertical, HaloTokens.Spacing.xs)
            .background(
                HaloTokens.Color.sidebarSelection.color.opacity(
                    isSelected ? AskWash.pressed : hovering ? AskWash.hover : 0),
                in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        }
    }
}
