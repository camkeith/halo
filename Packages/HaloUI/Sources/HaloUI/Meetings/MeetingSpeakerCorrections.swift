import AppKit
import HaloCore
import SwiftUI

/// One correction of who said what (add-meeting-speakers slice 2). Each is one Undo, named by `undoName`.
public enum MeetingSpeakerCorrection: Equatable, Sendable {
    case link(speaker: String, person: String)
    /// Adds a person to People and links them.
    case add(speaker: String, name: String)
    case unlink(speaker: String)
    case isMe(speaker: String, Bool)
    /// "Same Person As": the speaker's lines read as the other's from now on.
    case join(speaker: String, into: String)
    case separate(speaker: String)
    case move(lines: [String], to: MeetingSpokenBy.Target)

    public var undoName: String {
        switch self {
        case .link, .add: "Link Speaker"
        case .unlink: "Unlink Speaker"
        case .isMe(_, true): "Mark Speaker as Me"
        case .isMe(_, false): "Unmark Speaker"
        case .join: "Join Speakers"
        case .separate: "Separate Speakers"
        case .move: "Change Speaker"
        }
    }
}

/// What the Speakers sheet and the Spoken By menus do. The App routes each closure to the store.
public struct MeetingSpeakerActions: Sendable {
    /// The people whose name holds the text, by name; nil when People could not be read.
    public var people: @MainActor @Sendable (String) async -> [MeetingSpeakersSheetState.Person]?
    /// False when the correction was refused; the sheet says so.
    public var correct: @MainActor @Sendable (MeetingSpeakerCorrection) async -> Bool
    /// The person's page, by their id in People; nil where there is none.
    public var openPerson: (@MainActor @Sendable (String) -> Void)?

    public init(
        people: @escaping @MainActor @Sendable (String) async -> [MeetingSpeakersSheetState.Person]? = { _ in [] },
        correct: @escaping @MainActor @Sendable (MeetingSpeakerCorrection) async -> Bool = { _ in true },
        openPerson: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        self.people = people
        self.correct = correct
        self.openPerson = openPerson
    }
}

/// Whom a line of a finished meeting can be moved to (add-meeting-speakers task 2.3): the speakers of its track and
/// New Speaker. Empty until the track was told apart.
public struct MeetingSpokenBy: Equatable, Sendable {
    public enum Target: Equatable, Hashable, Sendable {
        case speaker(String)
        case newSpeaker
    }

    public struct Choice: Equatable, Sendable, Identifiable {
        public var id: String
        /// "Jon" or "Speaker 2", also where the transcript still reads "Others" for its one speaker.
        public var label: String
    }

    /// By track; a track without speakers has none.
    public private(set) var choices: [MeetingSpeaker: [Choice]] = [:]
    /// The speaker each line shows after joins, by line.
    public private(set) var current: [String: String] = [:]

    public static let title = "Spoken By"
    public static let turnTitle = "Whole Turn Spoken By"
    public static let newSpeaker = "New Speaker"

    static func make(_ input: MeetingViewInput) -> MeetingSpokenBy {
        var result = MeetingSpokenBy()
        guard input.phase == .done, !input.speakers.isEmpty else { return result }
        for track in input.inPerson ? [MeetingSpeaker.me, .others] : [.others] {
            let listed = MeetingSpeakerNames.listed(input.speakers, track: track == .me ? .me : .others)
            guard !listed.isEmpty else { continue }
            result.choices[track] = listed.map { Choice(id: $0.id, label: MeetingSpeakersSheetState.label($0)) }
        }
        var shown: [String: String?] = [:]
        for segment in input.shownSegments where result.choices[segment.speaker] != nil {
            guard let speaker = segment.speakerID else { continue }
            let target = shown[speaker] ?? MeetingSpeakerNames.resolve(speaker, in: input.speakers)?.id
            shown[speaker] = target
            if let target { result.current[segment.id] = target }
        }
        return result
    }

    /// The lines of the turn `lineID` stands in: the rows under one speaker's name, up to the next name or gap.
    static func turn(of lineID: String, in items: [MeetingTranscriptItem]) -> [String] {
        func row(_ index: Int) -> MeetingRow? {
            if items.indices.contains(index), case .row(let row) = items[index] { row } else { nil }
        }
        guard var first = items.firstIndex(where: { $0.id == "row:\(lineID)" }) else { return [] }
        while row(first)?.showsSpeaker == false, row(first - 1) != nil { first -= 1 }
        var lines = [row(first)?.id].compactMap { $0 }
        var next = first + 1
        while let following = row(next), !following.showsSpeaker {
            lines.append(following.id)
            next += 1
        }
        return lines
    }

    /// The move of a line, or of its whole turn; nil when every line already shows that speaker, or the line is gone.
    static func move(
        _ lineID: String, wholeTurn: Bool, to target: Target, in state: MeetingViewState
    ) -> MeetingSpeakerCorrection? {
        let turn = turn(of: lineID, in: state.items)
        let lines = wholeTurn ? turn : turn.filter { $0 == lineID }
        guard !lines.isEmpty else { return nil }
        if case .speaker(let id) = target, lines.allSatisfy({ state.spokenBy.current[$0] == id }) { return nil }
        return .move(lines: lines, to: target)
    }
}

/// What the Spoken By menus of one line need.
struct MeetingLineSpeakers {
    let choices: [MeetingSpokenBy.Choice]
    let current: String?
    /// Moves the line, or its whole turn.
    let move: @MainActor (MeetingSpokenBy.Target, _ wholeTurn: Bool) -> Void
    /// Asks in a sheet: a VoiceOver action holds no submenu.
    let ask: @MainActor (_ wholeTurn: Bool) -> Void

    /// "Spoken By" and "Whole Turn Spoken By", as submenus over a line's words.
    @MainActor var menuItems: [NSMenuItem] {
        [(MeetingSpokenBy.title, false), (MeetingSpokenBy.turnTitle, true)].map { title, wholeTurn in
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            for choice in choices {
                let speaker = MenuAction.item(MeetingSpeakerNames.isolated(choice.label)) { [move] in
                    move(.speaker(choice.id), wholeTurn)
                }
                speaker.state = choice.id == current ? .on : .off
                menu.addItem(speaker)
            }
            menu.addItem(.separator())
            menu.addItem(MenuAction.item(MeetingSpokenBy.newSpeaker) { [move] in move(.newSpeaker, wholeTurn) })
            item.submenu = menu
            return item
        }
    }
}

/// One Spoken By menu: a check beside the speaker the line shows, the others, and New Speaker.
struct MeetingSpokenByMenu: View {
    let speakers: MeetingLineSpeakers
    let wholeTurn: Bool

    var body: some View {
        Menu(wholeTurn ? MeetingSpokenBy.turnTitle : MeetingSpokenBy.title) {
            ForEach(speakers.choices) { choice in
                Toggle(
                    MeetingSpeakerNames.isolated(choice.label),
                    isOn: Binding(
                        get: { choice.id == speakers.current },
                        set: { _ in speakers.move(.speaker(choice.id), wholeTurn) }))
            }
            Divider()
            Button(MeetingSpokenBy.newSpeaker) { speakers.move(.newSpeaker, wholeTurn) }
        }
    }
}

/// The same choice as a sheet, opened by the VoiceOver actions "Spoken By" and "Whole Turn Spoken By".
struct MeetingSpokenBySheet: View {
    let wholeTurn: Bool
    let choices: [MeetingSpokenBy.Choice]
    /// The speaker chosen, nil on Cancel.
    let finish: @MainActor (MeetingSpokenBy.Target?) -> Void
    @State private var selection: MeetingSpokenBy.Target

    init(
        wholeTurn: Bool, choices: [MeetingSpokenBy.Choice], current: String?,
        finish: @escaping @MainActor (MeetingSpokenBy.Target?) -> Void
    ) {
        self.wholeTurn = wholeTurn
        self.choices = choices
        self.finish = finish
        _selection = State(initialValue: (current ?? choices.first?.id).map { .speaker($0) } ?? .newSpeaker)
    }

    private var title: String { wholeTurn ? MeetingSpokenBy.turnTitle : MeetingSpokenBy.title }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            Picker(title, selection: $selection) {
                ForEach(choices) {
                    Text(MeetingSpeakerNames.isolated($0.label))
                        .accessibilityLabel($0.label)
                        .tag(MeetingSpokenBy.Target.speaker($0.id))
                }
                Text(MeetingSpokenBy.newSpeaker).tag(MeetingSpokenBy.Target.newSpeaker)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer()
                Button("Cancel", role: .cancel) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary, size: .regular))
                Button("Change Speaker") { finish(selection) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary, size: .regular))
            }
        }
        .frame(width: 320)
        .padding(HaloTokens.Spacing.xl2)
        .background(HaloTokens.Color.surface.color, ignoresSafeAreaEdges: .all)
    }
}

/// Presents `MeetingSpokenBySheet` for the page's `spokenBy` dialog.
struct MeetingSpokenByDialog: ViewModifier {
    @Binding var dialog: MeetingViewDialog?
    let state: MeetingViewState
    let move: @MainActor (MeetingSpeakerCorrection) -> Void

    private var asked: (line: MeetingRow, wholeTurn: Bool)? {
        guard case .spokenBy(let id, let wholeTurn) = dialog else { return nil }
        for case .row(let row) in state.items where row.id == id { return (row, wholeTurn) }
        return nil
    }

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: Binding(
                get: { asked != nil }, set: { if !$0, case .spokenBy = dialog { dialog = nil } })
        ) {
            if let asked {
                MeetingSpokenBySheet(
                    wholeTurn: asked.wholeTurn, choices: state.spokenBy.choices[asked.line.speaker] ?? [],
                    current: state.spokenBy.current[asked.line.id]
                ) { target in
                    dialog = nil
                    let correction = target.flatMap {
                        MeetingSpokenBy.move(asked.line.id, wholeTurn: asked.wholeTurn, to: $0, in: state)
                    }
                    if let correction { move(correction) }
                }
            }
        }
    }
}
