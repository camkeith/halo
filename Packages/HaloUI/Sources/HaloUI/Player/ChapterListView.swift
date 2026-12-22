import HaloCore
import SwiftUI

/// The Chapters list's state (add-meeting-replay task 3.5): the row the arrow keys chose, apart from the current
/// chapter, which only playback changes. Rows are keyed by chapter id, so a list that gets new chapters while open
/// keeps its row when it is still there.
public struct ChapterListState: Equatable, Sendable {
    public enum Key: Sendable { case up, down, returnKey, escape }
    public enum Effect: Equatable, Sendable {
        case none
        case play(MeetingChapter)
        case close
    }

    public private(set) var chapters: [MeetingChapter]
    public private(set) var currentID: Int?
    public private(set) var selectedID: Int?

    /// The list opens on the current chapter, or the first.
    public init(chapters: [MeetingChapter], currentID: Int?) {
        self.chapters = chapters
        self.currentID = currentID
        selectedID = chapters.contains { $0.id == currentID } ? currentID : chapters.first?.id
    }

    public var selected: MeetingChapter? { chapters.first { $0.id == selectedID } }

    /// New chapters or a new current one, while the list is open.
    public mutating func update(chapters: [MeetingChapter], currentID: Int?) {
        self.chapters = chapters
        self.currentID = currentID
        if !chapters.contains(where: { $0.id == selectedID }) {
            selectedID = chapters.contains { $0.id == currentID } ? currentID : chapters.first?.id
        }
    }

    /// A click plays the row and leaves the list open with it chosen.
    public mutating func choose(_ chapter: MeetingChapter) -> Effect {
        guard chapters.contains(chapter) else { return .none }
        selectedID = chapter.id
        return .play(chapter)
    }

    public mutating func handle(_ key: Key) -> Effect {
        switch key {
        case .up, .down:
            guard !chapters.isEmpty else { return .none }
            let index = chapters.firstIndex { $0.id == selectedID } ?? (key == .down ? -1 : chapters.count)
            selectedID = chapters[min(max(index + (key == .down ? 1 : -1), 0), chapters.count - 1)].id
            return .none
        case .returnKey:
            return selected.map(Effect.play) ?? .none
        case .escape:
            return .close
        }
    }

    /// What VoiceOver reads for a row: "Thermal, starts at 4:16, current".
    public func spoken(_ chapter: MeetingChapter) -> String {
        "\(chapter.title), starts at \(PlayerTime.elapsed(Double(chapter.startMilliseconds) / 1_000))"
            + (chapter.id == currentID ? ", current" : "")
    }
}

/// The meeting player's Chapters popover: one row per chapter with its title, its start time in Martian Mono at the
/// right and a check on the current one. Up and Down move, Return plays, Escape closes; a click plays and leaves the
/// list open. A model's titles are New York, the first words said are SF Pro.
public struct ChapterListView: View {
    public static let title = "Chapters"
    static let width: CGFloat = 360
    static let rowHeight: CGFloat = 34
    /// More rows than this scroll.
    static let visibleRows = 10

    private let chapters: [MeetingChapter]
    private let currentID: Int?
    private let play: @MainActor (MeetingChapter) -> Void
    private let close: @MainActor () -> Void
    @State private var state: ChapterListState
    @FocusState private var focused: Bool

    public init(
        chapters: [MeetingChapter], currentID: Int?, play: @escaping @MainActor (MeetingChapter) -> Void,
        close: @escaping @MainActor () -> Void
    ) {
        self.chapters = chapters
        self.currentID = currentID
        self.play = play
        self.close = close
        _state = State(initialValue: ChapterListState(chapters: chapters, currentID: currentID))
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(state.chapters) { chapter in
                        ChapterRow(
                            chapter: chapter, isCurrent: chapter.id == state.currentID,
                            isSelected: chapter.id == state.selectedID, spoken: state.spoken(chapter)
                        ) { run(state.choose(chapter)) }
                        .id(chapter.id)
                    }
                }
                .padding(.vertical, HaloTokens.Spacing.xs)
            }
            .scrollIndicators(state.chapters.count > Self.visibleRows ? .automatic : .hidden)
            .frame(width: Self.width, height: Self.height(rows: state.chapters.count))
            .onAppear {
                focused = true
                if let id = state.selectedID { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: state.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .background(HaloTokens.Color.surface.color)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.upArrow) { key(.up) }
        .onKeyPress(.downArrow) { key(.down) }
        .onKeyPress(.return) { key(.returnKey) }
        .onKeyPress(.escape) { key(.escape) }
        .onChange(of: chapters) { _, chapters in state.update(chapters: chapters, currentID: currentID) }
        .onChange(of: currentID) { _, id in state.update(chapters: chapters, currentID: id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.title)
    }

    static func height(rows: Int) -> CGFloat {
        CGFloat(min(max(rows, 1), visibleRows)) * rowHeight + 2 * HaloTokens.Spacing.xs
    }

    private func key(_ key: ChapterListState.Key) -> KeyPress.Result {
        let before = state.selectedID
        run(state.handle(key))
        if state.selectedID != before, let selected = state.selected {
            AccessibilityNotification.Announcement(state.spoken(selected)).post()
        }
        return .handled
    }

    private func run(_ effect: ChapterListState.Effect) {
        switch effect {
        case .none: break
        case .play(let chapter): play(chapter)
        case .close: close()
        }
    }
}

private struct ChapterRow: View {
    let chapter: MeetingChapter
    let isCurrent: Bool
    let isSelected: Bool
    let spoken: String
    let action: @MainActor () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .opacity(isCurrent ? 1 : 0)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(chapter.title)
                    .haloTextStyle(
                        chapter.source == .firstWords
                            ? HaloTokens.Typography.readingHuman : HaloTokens.Typography.readingMachine
                    )
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: HaloTokens.Spacing.sm)
                Text(PlayerTime.elapsed(Double(chapter.startMilliseconds) / 1_000))
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .frame(height: ChapterListView.rowHeight)
            .background {
                if isSelected || hovering {
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                        .fill((isSelected ? HaloTokens.Color.selection : HaloTokens.Color.sunken).color)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, HaloTokens.Spacing.xs)
        .onHover { hovering = $0 }
        .help(chapter.title)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
