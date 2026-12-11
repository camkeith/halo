import AppKit
import HaloCore
import HaloUI
import SwiftUI

/// What showing or hiding calendars does (D3, CD rows 17 to 19): one calendar, all of them (⌘-click), or only one
/// (⌥⌘-click). Halo kinds toggle in Settings › Calendar's set. Pure over the section, so tests call it directly.
@MainActor enum CalendarVisibility {
    enum Click: Equatable { case plain, all, only }

    static func click(_ calendar: CalendarInfo, _ click: Click, in section: CalendarSection) {
        let calendars = section.model.service.calendars
        var hidden = section.model.hiddenCalendars
        let isHidden = section.model.service.hiddenCalendarIDs.contains(calendar.id)
        switch click {
        case .plain:
            if isHidden {
                hidden = hidden.filter { $0.resolvedID(in: calendars) != calendar.id }
            } else {
                hidden.insert(HiddenCalendar(calendar))
            }
        case .all:
            // ⌘-click: every calendar takes the state this one is turning to.
            hidden = isHidden ? [] : Set(calendars.map(HiddenCalendar.init))
        case .only:
            hidden = Set(calendars.filter { $0.id != calendar.id }.map(HiddenCalendar.init))
        }
        let wasShowingEvent = section.model.openPopover
        section.setHiddenCalendars(hidden)
        if case .event? = wasShowingEvent, section.model.openPopover == nil {
            section.popovers.dismissEventImmediately()
        }
    }

    static func toggle(_ kind: CalendarHaloKind, in section: CalendarSection) {
        section.update { settings in
            if settings.haloKinds.contains(kind) {
                settings.haloKinds.remove(kind)
            } else {
                settings.haloKinds.insert(kind)
            }
        }
    }

    static func click(for event: NSEvent?) -> Click {
        let flags = event?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        if flags.contains([.command, .option]) { return .only }
        if flags.contains(.command) { return .all }
        return .plain
    }
}

/// The Calendars group (account headers, a checkbox, the calendar's swatch and name per row) and the Halo group (one
/// row per kind with a source, its kind symbol, never a swatch; Dictations with the lane's tick as its legend). The
/// sidebar and the header's hidden popover show the same rows.
struct CalendarListView: View {
    @Bindable var section: CalendarSection
    var showsCalendars = true
    var inSidebar = false
    @FocusState private var headerFocused: Bool
    @State private var flashingHeader = false

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            if showsCalendars {
                let groups = accounts
                let hiddenIDs = section.model.service.hiddenCalendarIDs
                if inSidebar, !groups.isEmpty {
                    sidebarHeader
                }
                ForEach(groups, id: \.id) { account in
                    Text(account.title)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink3.color)
                        .padding(.top, HaloTokens.Spacing.xs)
                    ForEach(account.calendars) { calendar in
                        calendarRow(calendar, shown: !hiddenIDs.contains(calendar.id))
                    }
                }
            }
            let kinds = (inSidebar ? section.sourcedKinds : section.hiddenListRows?.kinds ?? [])
                .sorted { $0.rawValue < $1.rawValue }
            if !kinds.isEmpty {
                Text("Halo")
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .padding(.top, HaloTokens.Spacing.xs)
                ForEach(kinds, id: \.self) { kind in
                    kindRow(kind)
                }
            }
        }
    }

    private var sidebarHeader: some View {
        let revealID = section.calendarListRevealID
        return Text("Calendars")
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                flashingHeader ? HaloTokens.Color.selection.color : .clear,
                in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
            )
            .accessibilityAddTraits(.isHeader)
            .focusable()
            .focused($headerFocused)
            .task(id: revealID) {
                flashingHeader = false
                guard section.beginCalendarListFlash(for: revealID) else { return }
                headerFocused = true
                flashingHeader = true
                let duration = section.model.reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.quick
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: duration)) { flashingHeader = false }
            }
    }

    private struct Account: Identifiable {
        var id: String
        var title: String
        var calendars: [CalendarInfo]
    }

    private var accounts: [Account] {
        var order: [String] = []
        var groups: [String: Account] = [:]
        for calendar in section.model.service.calendars {
            guard inSidebar || section.hiddenListRows?.calendarIDs.contains(calendar.id) == true else { continue }
            if groups[calendar.sourceID] == nil {
                order.append(calendar.sourceID)
                groups[calendar.sourceID] = Account(id: calendar.sourceID, title: calendar.accountTitle, calendars: [])
            }
            groups[calendar.sourceID]?.calendars.append(calendar)
        }
        return order.compactMap { groups[$0] }
    }

    private func calendarRow(_ calendar: CalendarInfo, shown: Bool) -> some View {
        let swatch = CalendarBlockContent.swatch(calendar.color)
        return nativeRow(title: calendar.title, isOn: shown) {
            let click = inSidebar ? CalendarVisibility.click(for: NSApp.currentEvent) : .plain
            CalendarVisibility.click(calendar, click, in: section)
        } mark: {
            CalendarSwatchDot(swatch: swatch)
        }
    }

    @ViewBuilder private func kindRow(_ kind: CalendarHaloKind) -> some View {
        if !inSidebar {
            nativeRow(title: kind.pluralTitle, isOn: section.settings.haloKinds.contains(kind)) {
                CalendarVisibility.toggle(kind, in: section)
            } mark: {
                Image(systemName: kind.symbol)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .accessibilityHidden(true)
            }
        } else {
            sidebarKindRow(kind)
        }
    }

    @ViewBuilder private func nativeRow(
        title: String, isOn: Bool, toggle: @escaping () -> Void, @ViewBuilder mark: () -> some View
    ) -> some View {
        let row = HStack(spacing: HaloTokens.Spacing.sm) {
            CalendarVisibilityCheckbox(title: title, isOn: isOn, toggle: toggle)
                .fixedSize()
            mark()
                .allowsHitTesting(inSidebar)
        }
        if inSidebar {
            row
        } else {
            row
                .padding(.vertical, 3)
                .padding(.horizontal, HaloTokens.Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    // The native checkbox receives its own clicks. The background covers the rest of the row.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: toggle)
                        .accessibilityHidden(true)
                }
                .modifier(CalendarRowHover(reduceMotion: section.model.reduceMotion))
        }
    }

    private func sidebarKindRow(_ kind: CalendarHaloKind) -> some View {
        CalendarListRow(
            isOn: section.settings.haloKinds.contains(kind), label: kind.pluralTitle,
            toggle: { CalendarVisibility.toggle(kind, in: section) },
            trailing: {
                if kind == .dictation {
                    // The legend for the grid's dictation lane: the same 2 pt ink-3 tick (D28).
                    Capsule().fill(HaloTokens.Color.ink3.color).frame(width: 2, height: 12)
                        .accessibilityHidden(true)
                }
            },
            leading: {
                Image(systemName: kind.symbol)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .frame(width: 12)
            }
        )
    }
}

/// A native checkbox keeps its own focus and Space action in a calendar list.
private struct CalendarVisibilityCheckbox: NSViewRepresentable {
    let title: String
    let isOn: Bool
    let toggle: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        NSButton(checkboxWithTitle: title, target: context.coordinator, action: #selector(Coordinator.press))
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        button.state = isOn ? .on : .off
        button.toolTip = isOn ? "Hide \(title)" : "Show \(title)"
        context.coordinator.toggle = toggle
    }

    final class Coordinator: NSObject {
        var toggle: (() -> Void)?
        @objc func press() { toggle?() }
    }
}

extension CalendarHaloKind {
    /// The kind's symbol, as its section draws it.
    var symbol: String {
        switch self {
        case .meeting: LibrarySection.meetings.systemImage
        case .recording: "waveform"
        case .dictation: LibrarySection.dictations.systemImage
        }
    }
}

/// One checkbox row: the checkbox, a leading mark, the label wrapping as needed, an optional trailing mark, and the
/// hover fill step. Space toggles it when focused.
struct CalendarListRow<Leading: View, Trailing: View>: View {
    let isOn: Bool
    let label: String
    let toggle: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var leading: () -> Leading

    @State private var hovered = false

    init(
        isOn: Bool, label: String, toggle: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.isOn = isOn
        self.label = label
        self.toggle = toggle
        self.trailing = trailing
        self.leading = leading
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle((isOn ? HaloTokens.Color.graphite : HaloTokens.Color.ink3).color)
                leading()
                Text(label)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                trailing()
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, HaloTokens.Spacing.xs)
            .background(
                (hovered ? HaloTokens.Color.sunken.color : .clear),
                in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "Shown" : "Hidden")
    }
}

/// A calendar's color as a small rounded square (the user's data color, L11).
struct CalendarSwatchDot: View {
    let swatch: CalendarSwatch
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(swatch.color(dark: colorScheme == .dark))
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}
