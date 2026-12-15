import SwiftUI

public struct AskChatRowInput: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case writing(since: Date)
        case waiting, unread
        case queued(position: Int, predecessor: String?)

        public func status(at now: Date) -> String? {
            switch self {
            case .idle: nil
            case .writing(let since): "Writing · \(AskTimeFormat.clock(now.timeIntervalSince(since)))"
            case .waiting: "Waiting"
            case .queued(let position, let predecessor):
                (predecessor.map { "Waiting · starts after \($0)" } ?? "Waiting") + " · #\(position)"
            case .unread: "Unread"
            }
        }
    }

    public let id: String
    public let title: String
    public let updatedAt: Date
    public let state: State

    public init(id: String, title: String, updatedAt: Date, state: State = .idle) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.state = state
    }

    static func newestFirst(_ chats: [Self]) -> [Self] {
        chats.sorted {
            $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
        }
    }
}

public struct AskChatListView: View {
    public struct Day: Identifiable, Sendable {
        public let id: Date
        public let chats: [AskChatRowInput]
    }

    public nonisolated static func days(for chats: [AskChatRowInput], calendar: Calendar) -> [Day] {
        let grouped = Dictionary(grouping: AskChatRowInput.newestFirst(chats)) {
            calendar.startOfDay(for: $0.updatedAt)
        }
        return grouped.map { Day(id: $0.key, chats: $0.value) }.sorted { $0.id > $1.id }
    }

    private let chats: [AskChatRowInput]
    private let format: AskTimeFormat
    private let now: Date
    /// False draws a writing chat's timer at `now` (fixtures with a fixed date); true ticks with the live clock.
    private let ticks: Bool
    private let open: (String) -> Void
    private let rename: ((String) -> Void)?
    private let moveToTrash: (String) -> Void

    public init(
        chats: [AskChatRowInput], format: AskTimeFormat = AskTimeFormat(), now: Date = .now, ticks: Bool = true,
        open: @escaping (String) -> Void, rename: ((String) -> Void)? = nil, moveToTrash: @escaping (String) -> Void
    ) {
        self.chats = chats
        self.format = format
        self.now = now
        self.ticks = ticks
        self.open = open
        self.rename = rename
        self.moveToTrash = moveToTrash
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: HaloTokens.Layout.sectionGap) {
                ForEach(Self.days(for: chats, calendar: format.calendar)) { day in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                        DayHeaderRow(
                            header: LibraryFormat.dayHeader(day.id, calendar: format.calendar, now: now),
                            date: LibraryFormat.headerDate(day.id, calendar: format.calendar, now: now)
                        )
                        ForEach(day.chats) { chat in
                            AskChatRow(chat: chat, format: format, now: now, ticks: ticks, open: open)
                                .contextMenu {
                                    Button("Open") { open(chat.id) }
                                    if let rename { Button("Rename…") { rename(chat.id) } }
                                    Button("Move to Trash", role: .destructive) { moveToTrash(chat.id) }
                                        .keyboardShortcut(.delete, modifiers: .command)
                                }
                        }
                    }
                }
            }
            .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
            .padding(HaloTokens.Layout.contentInset)
            .frame(maxWidth: .infinity)
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }
}

struct AskChatRow: View {
    let chat: AskChatRowInput
    let format: AskTimeFormat
    let now: Date
    var ticks = true
    let open: (String) -> Void

    var body: some View {
        if ticks, case .writing(let since) = chat.state {
            SwiftUI.TimelineView(.periodic(from: since, by: 1)) { context in row(at: context.date) }
        } else {
            row(at: now)
        }
    }

    private func row(at date: Date) -> some View {
        let time = format.time(chat.updatedAt, now: now)
        let status = chat.state.status(at: date)
        let details = [time, status].compactMap { $0 }.joined(separator: ", ")
        return AskLedgerButton(labelText: chat.title, details: details) {
            open(chat.id)
        } label: {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Text(chat.title)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: HaloTokens.Spacing.xxs) {
                    Text(time)
                    rowStatus(status)
                }
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
    }

    @ViewBuilder private func rowStatus(_ status: String?) -> some View {
        switch chat.state {
        case .idle:
            EmptyView()
        case .writing, .waiting, .queued:
            Text(status ?? "").multilineTextAlignment(.trailing)
        case .unread:
            Circle()
                .fill(HaloTokens.Color.graphite.color)
                .frame(width: HaloTokens.Spacing.sm, height: HaloTokens.Spacing.sm)
                .accessibilityLabel("Unread")
        }
    }
}

/// Compact, wrapping rows shared by Recent, the full list and the quiet starter suggestions.
struct AskLedgerButton<Label: View>: View {
    let labelText: String
    let details: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovered = false

    var body: some View {
        label()
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .padding(.vertical, HaloTokens.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: HaloTokens.Layout.compactRow, alignment: .leading)
            .background {
                if hovered {
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.lg).fill(HaloTokens.Color.sunken.color)
                }
            }
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .overlay { AskPressControl(label: labelText, value: details, activate: action) }
            .onHover { hovered = $0 }
    }
}
