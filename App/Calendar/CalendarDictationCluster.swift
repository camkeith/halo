import AppKit
import HaloUI
import SwiftUI

@MainActor @Observable final class CalendarDictationCluster {
    enum Stop: Hashable { case list, open }

    let anchorID: String
    let model: CalendarModel
    let calendar: Calendar
    let router: any CalendarLinkRouter
    var selectedID: String
    var stop = Stop.list
    private var opening = false

    init(anchorID: String, model: CalendarModel, calendar: Calendar, router: any CalendarLinkRouter) {
        self.anchorID = anchorID
        selectedID = anchorID
        self.model = model
        self.calendar = calendar
        self.router = router
    }

    var items: [CalendarHaloItem] { Self.items(at: anchorID, in: model, calendar: calendar) }

    static func items(at anchorID: String, in model: CalendarModel, calendar: Calendar) -> [CalendarHaloItem] {
        guard let anchor = model.haloItems.first(where: { $0.id == anchorID && $0.kind == .dictation }) else {
            return []
        }
        let day = model.haloItems.filter {
            $0.kind == .dictation && calendar.isDate($0.start, inSameDayAs: anchor.start)
        }
        return DictationCalendarSource.clusters(day, calendar: calendar).first { $0.first?.id == anchorID } ?? []
    }

    func open(_ id: String) async -> Bool {
        guard !opening, items.contains(where: { $0.id == id }), router.availability(.openDictation(id)).isShown
        else { return false }
        opening = true
        selectedID = id
        defer { opening = false }
        return await router.perform(.openDictation(id))
    }

    func handle(_ event: NSEvent, keyboardNavigation: Bool, open: (String) -> Void) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let items = self.items
        let index = items.firstIndex { $0.id == selectedID }
        if event.keyCode == 48, flags.isEmpty || flags == .shift {
            let hasButton = index != nil && router.availability(.openDictation(selectedID)).isShown
            stop = keyboardNavigation && hasButton && stop == .list ? .open : .list
            return true
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 36, 76: open(selectedID)
        case 49 where stop == .open: open(selectedID)
        case 125, 126:
            guard stop == .list, !items.isEmpty else { return true }
            let step = event.keyCode == 125 ? 1 : -1
            let next = index.map { min(items.count - 1, max(0, $0 + step)) } ?? 0
            selectedID = items[next].id
        default: return false
        }
        return true
    }
}

struct CalendarDictationClusterView: View {
    let rows: CalendarDictationCluster
    let open: (String) -> Void
    @FocusState private var focused: CalendarDictationCluster.Stop?
    private let rowHeight: CGFloat = 28

    var body: some View {
        let items = rows.items
        let timeWidth = CalendarListTime.width(of: items.map(time))
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if let first = items.first, let last = items.last {
                Text(
                    "\(items.count) dictations, \(CalendarTimeText.range(first.start, last.start, calendar: rows.calendar))"
                )
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            let selected = item.id == rows.selectedID
                            Button {
                                open(item.id)
                            } label: {
                                HStack(spacing: HaloTokens.Spacing.sm) {
                                    Text(time(item))
                                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                                        .foregroundStyle(HaloTokens.Color.ink2.color)
                                        .fixedSize()
                                        .frame(width: timeWidth, alignment: .leading)
                                    Text(verbatim: String(item.title.prefix(while: { !$0.isNewline })))
                                        .haloTextStyle(HaloTokens.Typography.callout)
                                        .foregroundStyle(HaloTokens.Color.ink.color)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, HaloTokens.Spacing.xs)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: rowHeight)
                                .modifier(CalendarRowSelection(isSelected: selected, isFocused: focused == .list))
                                .modifier(CalendarRowHover(reduceMotion: rows.model.reduceMotion, isSelected: selected))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("calendar-cluster-row-\(item.id)")
                            .id(item.id)
                        }
                    }
                }
                .frame(idealHeight: height(for: items.count), maxHeight: height(for: items.count))
                .focusable(interactions: .edit)
                .focused($focused, equals: .list)
                .focusEffectDisabled()
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Dictations")
                .accessibilityIdentifier("calendar-cluster-list")
                .onChange(of: rows.selectedID) { _, id in proxy.scrollTo(id) }
            }
            let selectedID = rows.selectedID
            if items.contains(where: { $0.id == selectedID }),
                case .shown(let help) = rows.router.availability(.openDictation(selectedID))
            {
                Button("Open in Dictations") { open(selectedID) }
                    .buttonStyle(.borderedProminent)
                    .tint(HaloTokens.Color.graphite.color)
                    .focusable(interactions: .edit)
                    .focused($focused, equals: .open)
                    .help(help)
                    .accessibilityHint(help)
                    .accessibilityIdentifier("calendar-cluster-open")
            }
        }
        .padding(HaloTokens.Spacing.lg)
        .task {
            await Task.yield()
            focused = rows.stop
        }
        .onChange(of: items.map(\.id)) { _, ids in
            if !ids.contains(rows.selectedID) { rows.stop = .list }
        }
        .onChange(of: rows.stop) { _, stop in focused = stop }
        .onChange(of: focused) { _, stop in
            if let stop { rows.stop = stop }
        }
    }

    private func time(_ item: CalendarHaloItem) -> String {
        CalendarTimeText.time(item.start, calendar: rows.calendar)
    }

    private func height(for count: Int) -> CGFloat { CGFloat(min(8, count)) * rowHeight }
}
