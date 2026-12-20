import HaloCore
import SwiftUI

/// The one question before Forget (add-agent-memory D6): what goes now, what the owner can delete too, and what stays. An
/// empty group is left out, so a fact that stands nowhere else is one sentence and two buttons. The app counts and writes.
public struct MemoryForgetState: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        /// Something that Show lists.
        public struct Item: Equatable, Identifiable, Sendable {
            public let id: String
            public let text: String
            /// Open, or Forget… for another memory. Nil when there is nothing to press.
            public let action: String?

            public init(id: String, text: String, action: String? = nil) {
                self.id = id
                self.text = text
                self.action = action
            }
        }

        public let text: String
        public let items: [Item]

        public init(_ text: String, items: [Item] = []) {
            self.text = text
            self.items = items
        }
    }

    public typealias Choice = MemoryForgetChoice

    /// "The dictation where you said it, with its audio."
    public struct Box: Equatable, Sendable {
        public let choice: Choice
        public let title: String
        /// What goes, because it may hold other words.
        public let items: [Line.Item]
        /// What the owner should know before they tick it, such as the names of versions that go.
        public let detail: String?
        /// Why it cannot be ticked now.
        public let blocked: String?

        public init(
            _ choice: Choice, title: String, items: [Line.Item] = [], detail: String? = nil, blocked: String? = nil
        ) {
            self.choice = choice
            self.title = title
            self.items = items
            self.detail = detail
            self.blocked = blocked
        }
    }

    public var title: String
    public var goes: [Line]
    public var boxes: [Box]
    public var stays: [Line]
    /// "This can’t be undone. Earlier backups, exports and answers in other words can still hold it."
    public var end: String
    public var confirm: String
    /// "Not forgotten. Try again."
    public var problem: String?

    public init(
        title: String, goes: [Line] = [], boxes: [Box] = [], stays: [Line] = [], end: String,
        confirm: String = "Forget",
        problem: String? = nil
    ) {
        self.title = title
        self.goes = goes
        self.boxes = boxes
        self.stays = stays
        self.end = end
        self.confirm = confirm
        self.problem = problem
    }
}

/// Shown instead of the question while Halo looks for everything that says the words, which takes seconds in a library
/// with thousands of earlier versions.
public struct MemoryForgetSearchingView: View {
    private let cancel: @MainActor () -> Void

    public init(cancel: @escaping @MainActor () -> Void) { self.cancel = cancel }

    public var body: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            MemoryLooking()
            Spacer()
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
                .buttonStyle(HaloButtonStyle(.secondary))
        }
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 480)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }
}

private struct MemoryLooking: View {
    static let words = "Looking through your library…"

    var body: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            ProgressView().controlSize(.small)
            Text(verbatim: Self.words)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.words)
        .onAppear { AccessibilityNotification.Announcement(Self.words).post() }
    }
}

public struct MemoryForgetSheet: View {
    private let state: MemoryForgetState
    @Binding private var chosen: Set<MemoryForgetState.Choice>
    private let isBusy: Bool
    private let open: @MainActor (MemoryForgetState.Line.Item.ID) -> Void
    private let cancel: @MainActor () -> Void
    private let confirm: @MainActor () -> Void
    @State private var shown: Set<String>
    @State private var contentHeight: CGFloat = 0
    @FocusState private var cancelFocused: Bool

    /// `shown` opens those lines from the start, for fixtures.
    public init(
        state: MemoryForgetState, chosen: Binding<Set<MemoryForgetState.Choice>>, isBusy: Bool = false,
        shown: Set<String> = [],
        open: @escaping @MainActor (MemoryForgetState.Line.Item.ID) -> Void,
        cancel: @escaping @MainActor () -> Void, confirm: @escaping @MainActor () -> Void
    ) {
        self.state = state
        _chosen = chosen
        self.isBusy = isBusy
        self.open = open
        self.cancel = cancel
        self.confirm = confirm
        _shown = State(initialValue: shown)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            ScrollView {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
                    Text(verbatim: state.title)
                        .haloTextStyle(HaloTokens.Typography.titlePane)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if !state.goes.isEmpty {
                        group("Goes now") { ForEach(state.goes, id: \.text, content: line) }
                    }
                    if !state.boxes.isEmpty {
                        group("You can also delete") { ForEach(state.boxes, id: \.choice, content: checkbox) }
                    }
                    if !state.stays.isEmpty {
                        group("Stays") { ForEach(state.stays, id: \.text, content: line) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    contentHeight = $0
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, 440))
            // Outside the list, so it is never scrolled away.
            text(state.end)
            if let problem = state.problem {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    StatusGlyph(.problem)
                    text(problem)
                }
            }
            HStack(spacing: HaloTokens.Spacing.sm) {
                if isBusy { MemoryLooking() }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .focused($cancelFocused)
                Button(state.confirm, role: .destructive, action: confirm)
                    .buttonStyle(HaloButtonStyle(.destructive))
            }
        }
        .defaultFocus($cancelFocused, true)
        .disabled(isBusy)
        .interactiveDismissDisabled(isBusy)
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 480)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .onChange(of: state.problem) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
    }

    /// Below a box's words.
    private static let indent = HaloCheckboxStyle.side + HaloTokens.Spacing.sm

    private func group(_ title: String, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    private func checkbox(_ box: MemoryForgetState.Box) -> some View {
        let isOn = Binding {
            chosen.contains(box.choice)
        } set: { isOn in
            if isOn { chosen.insert(box.choice) } else { chosen.remove(box.choice) }
        }
        return VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                Toggle(isOn: isOn) { text(box.title) }
                    .toggleStyle(.haloCheckbox)
                    .disabled(box.blocked != nil)
                    .accessibilityHint([box.detail, box.blocked].compactMap(\.self).joined(separator: " "))
                if !box.items.isEmpty {
                    Spacer(minLength: 0)
                    show(box.title)
                }
            }
            if let detail = box.detail {
                text(detail, ink: HaloTokens.Color.ink2).padding(.leading, Self.indent)
            }
            if shown.contains(box.title) { list(box.items) }
            if let blocked = box.blocked {
                text(blocked, ink: HaloTokens.Color.ink2).padding(.leading, Self.indent)
            }
        }
    }

    private func line(_ line: MemoryForgetState.Line) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                text(line.text)
                if !line.items.isEmpty {
                    Spacer(minLength: 0)
                    show(line.text)
                }
            }
            if shown.contains(line.text) { list(line.items) }
        }
    }

    private func show(_ line: String) -> some View {
        button(shown.contains(line) ? "Hide" : "Show") {
            if shown.remove(line) == nil { shown.insert(line) }
        }
        .accessibilityHint(line)
    }

    private func list(_ items: [MemoryForgetState.Line.Item]) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    text(item.text)
                    Spacer(minLength: 0)
                    if let action = item.action {
                        button(action) { open(item.id) }.accessibilityLabel("\(action) \(item.text)")
                    }
                }
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.md)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .background(HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.xl))
    }

    private func text(_ text: String, ink: ColorToken = HaloTokens.Color.ink) -> some View {
        Text(verbatim: text)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(ink.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ title: String, _ action: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: action).askControlStyle(AskPlainButtonStyle(appearance: .system))
    }
}
