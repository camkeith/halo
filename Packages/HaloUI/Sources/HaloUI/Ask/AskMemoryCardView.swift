import SwiftUI

/// What the card under a reply says about a request to remember (add-agent-memory D4). It states what the library
/// holds, whatever the reply above it says.
public struct AskMemoryCard: Equatable {
    public enum Kind: String, CaseIterable, Sendable {
        case fact = "Fact"
        case howHaloAnswers = "How Halo answers"
    }

    public enum Action: String, Sendable {
        case save = "Save"
        case edit = "Edit…"
        case notNow = "Not Now"
        case undo = "Undo"
        case open = "Open in Memory"
        case delete = "Delete"
        case cancel = "Cancel"
        case replace = "Replace"
        case keepBoth = "Keep Both"
        case turnOn = "Turn On"
    }

    /// "Delete them too", for what else a Delete takes.
    public struct Box: Equatable, Sendable {
        public var title: String
        public var isOn: Bool

        public init(_ title: String, isOn: Bool) {
            self.title = title
            self.isOn = isOn
        }
    }

    public var title: String?
    /// The exact sentence that Save would keep.
    public var words: String?
    /// Nil when there is no choice.
    public var kind: Kind?
    public var note: String?
    public var box: Box?
    public var actions: [Action]
    public var isBusy: Bool

    public init(
        title: String?, words: String? = nil, kind: Kind? = nil, note: String? = nil, box: Box? = nil,
        actions: [Action], isBusy: Bool = false
    ) {
        self.title = title
        self.words = words
        self.kind = kind
        self.note = note
        self.box = box
        self.actions = actions
        self.isBusy = isBusy
    }
}

public struct AskMemoryCardView: View {
    let card: AskMemoryCard
    let appearance: AskAppearance
    let choose: (AskMemoryCard.Kind) -> Void
    let tick: (Bool) -> Void
    let perform: (AskMemoryCard.Action) -> Void

    public init(
        card: AskMemoryCard, appearance: AskAppearance, choose: @escaping (AskMemoryCard.Kind) -> Void,
        tick: @escaping (Bool) -> Void, perform: @escaping (AskMemoryCard.Action) -> Void
    ) {
        self.card = card
        self.appearance = appearance
        self.choose = choose
        self.tick = tick
        self.perform = perform
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if let title = card.title {
                Text(title).font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink2.color)
            }
            if let words = card.words {
                Text(verbatim: words).haloTextStyle(HaloTokens.Typography.readingHuman).textSelection(.enabled)
            }
            if let kind = card.kind {
                Picker("Save as", selection: Binding(get: { kind }, set: { choose($0) })) {
                    ForEach(AskMemoryCard.Kind.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().askRowFocus()
            }
            if let note = card.note {
                Text(note).font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let box = card.box { AskMemoryBox(box: box, tick: tick).askRowFocus() }
            if !card.actions.isEmpty {
                HStack(spacing: HaloTokens.Spacing.xs) {
                    ForEach(card.actions, id: \.self) { action in
                        Button(action.rawValue) { perform(action) }
                            .askControlStyle(AskPlainButtonStyle(appearance: appearance)).askRowFocus()
                    }
                }
                // The labels, not their hover fills, align with the text above.
                .padding(.leading, -HaloTokens.Spacing.sm)
            }
        }
        .disabled(card.isBusy)
        .padding(HaloTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.xl))
        .accessibilityElement(children: .contain).accessibilityLabel("Memory")
    }
}

/// The ticked box of a Delete that Ask asks about, on the card and in the composer's notice.
struct AskMemoryBox: View {
    let box: AskMemoryCard.Box
    let tick: (Bool) -> Void

    var body: some View {
        Toggle(box.title, isOn: Binding(get: { box.isOn }, set: { tick($0) }))
            .toggleStyle(.haloCheckbox).font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink.color)
    }
}
