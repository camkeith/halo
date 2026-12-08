import SwiftUI

/// The bar above a diff or an As of view (design D14): what is shown, then its actions.
/// It sits on `surface` with a rule below, inside the detail column, never glass.
struct HistoryBanner: View {
    let title: String
    let restore: (@MainActor () -> Void)?
    let done: @MainActor () -> Void

    var body: some View {
        HStack(spacing: HaloTokens.Spacing.md) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.label)
                .foregroundStyle(HaloTokens.Color.ink.color)
                // Wraps rather than truncates beside the buttons in a narrow detail column.
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: HaloTokens.Spacing.md)
            if let restore {
                Button(NoteInspectorCopy.restoreVersion) { restore() }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .regular))
            }
            Button(NoteInspectorCopy.done) { done() }
                .buttonStyle(HaloButtonStyle(.primary, size: .regular))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, HaloTokens.Layout.contentInset)
        .padding(.vertical, HaloTokens.Spacing.md)
        .background(HaloTokens.Color.surface.color)
        .overlay(alignment: .bottom) {
            Rectangle().fill(HaloTokens.Color.rule.color).frame(height: 1)
        }
    }
}

/// A version's line diff against the version before it (design D14): removed lines struck on
/// `diffRemoved`, added lines on `diffAdded`, unchanged runs folded. Neutral fills only.
public struct DiffView: View {
    let state: DiffState
    let clock: NoteClock
    let restore: @MainActor () -> Void
    let done: @MainActor () -> Void

    public init(
        state: DiffState, clock: NoteClock, restore: @escaping @MainActor () -> Void,
        done: @escaping @MainActor () -> Void
    ) {
        self.state = state
        self.clock = clock
        self.restore = restore
        self.done = done
    }

    public static func bannerTitle(_ state: DiffState, clock: NoteClock) -> String {
        NoteInspectorCopy.comparing(clock.versionTime(state.comparedAt))
    }

    public var body: some View {
        VStack(spacing: 0) {
            HistoryBanner(title: Self.bannerTitle(state, clock: clock), restore: restore, done: done)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(state.rows) { row in
                        switch row {
                        case .line(_, let line): DiffLineView(line: line)
                        case .folded(_, let count): FoldedRunView(count: count)
                        }
                    }
                }
                .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
                .padding(HaloTokens.Layout.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(HaloTokens.Color.ground.color)
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .onExitCommand { done() }
    }
}

struct DiffLineView: View {
    let line: DiffLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Text(sign)
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink3.color)
                .frame(width: HaloTokens.Spacing.md)
            Text(line.text.isEmpty ? " " : line.text)
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle(line.kind == .removed ? HaloTokens.Color.ink2.color : HaloTokens.Color.ink.color)
                .strikethrough(line.kind == .removed, color: HaloTokens.Color.ink3.color)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, HaloTokens.Spacing.xxs)
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .background(fill)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.accessibilityValue)
        .accessibilityValue(line.accessibilityValue)
    }

    private var sign: String {
        switch line.kind {
        case .unchanged: " "
        case .added: "+"
        case .removed: "\u{2212}"
        }
    }

    private var fill: Color {
        switch line.kind {
        case .unchanged: .clear
        case .added: HaloTokens.Color.diffAdded.color
        case .removed: HaloTokens.Color.diffRemoved.color
        }
    }
}

struct FoldedRunView: View {
    let count: Int

    var body: some View {
        Text(NoteInspectorCopy.folded(count))
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink3.color)
            .padding(.vertical, HaloTokens.Spacing.sm)
            .padding(.leading, HaloTokens.Spacing.xl2 + HaloTokens.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(HaloTokens.Color.rule.color).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(HaloTokens.Color.rule.color).frame(height: 1) }
    }
}

/// The bar over a read-only As of view (design D14), or the whole view when the note did not
/// exist yet at that instant.
public struct AsOfBanner: View {
    let state: AsOfState
    let clock: NoteClock
    let restore: @MainActor () -> Void
    let done: @MainActor () -> Void

    public init(
        state: AsOfState, clock: NoteClock, restore: @escaping @MainActor () -> Void,
        done: @escaping @MainActor () -> Void
    ) {
        self.state = state
        self.clock = clock
        self.restore = restore
        self.done = done
    }

    public static func title(_ state: AsOfState, clock: NoteClock) -> String {
        NoteInspectorCopy.asOf(clock.instant(state.instant))
    }

    public var body: some View {
        HistoryBanner(title: Self.title(state, clock: clock), restore: state.existed ? restore : nil, done: done)
    }
}

/// An As of instant before the note was created: the banner and one sentence, nothing else.
public struct AsOfMissingView: View {
    let state: AsOfState
    let clock: NoteClock
    let done: @MainActor () -> Void

    public init(state: AsOfState, clock: NoteClock, done: @escaping @MainActor () -> Void) {
        self.state = state
        self.clock = clock
        self.done = done
    }

    public var body: some View {
        VStack(spacing: 0) {
            AsOfBanner(state: state, clock: clock, restore: {}, done: done)
            Text(NoteInspectorCopy.didNotExist)
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .padding(HaloTokens.Layout.contentInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .onExitCommand { done() }
    }
}
