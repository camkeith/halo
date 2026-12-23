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
    var keyboardNavigation: CalendarListKeyboardNavigation?
    @FocusState private var headerFocused: Bool
    @State private var flashingHeader = false

    var body: some View {
        let groups: [Account] = showsCalendars ? accounts : []
        let kinds = (inSidebar ? section.sourcedKinds : section.hiddenListRows?.kinds ?? [])
            .sorted { $0.rawValue < $1.rawValue }
        let rowPositions: [CalendarListKeyboardNavigation.RowID: Int] =
            keyboardNavigation.map { _ in
                let rowIDs =
                    groups.flatMap { $0.calendars.map { CalendarListKeyboardNavigation.RowID.calendar($0.id) } }
                    + kinds.map { CalendarListKeyboardNavigation.RowID.kind($0) }
                return Dictionary(uniqueKeysWithValues: rowIDs.enumerated().map { ($0.element, $0.offset) })
            } ?? [:]
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            if showsCalendars {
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
                        calendarRow(
                            calendar, shown: !hiddenIDs.contains(calendar.id),
                            position: rowPositions[.calendar(calendar.id)])
                    }
                }
            }
            if !kinds.isEmpty {
                Text("Halo")
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .padding(.top, HaloTokens.Spacing.xs)
                ForEach(kinds, id: \.self) { kind in
                    kindRow(kind, position: rowPositions[.kind(kind)])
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

    /// Every calendar by account in the sidebar; in the hidden-calendars popover, the ones hidden when it opened
    /// (D18: a checked row stays until the popover closes).
    private var accounts: [Account] {
        let calendars = section.model.service.calendars
        let listed: Set<String> =
            inSidebar ? Set(calendars.map(\.id)) : section.hiddenListRows?.calendarIDs ?? []
        let state = HiddenCalendarsPopoverState<String, CalendarHaloKind>(
            calendars: calendars.map {
                .init(id: $0.id, title: $0.title, accountID: $0.sourceID, accountTitle: $0.accountTitle)
            },
            hidden: listed, hiddenKinds: [])
        let byID = Dictionary(calendars.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return state.accounts.map { account in
            Account(id: account.id, title: account.title, calendars: account.calendars.compactMap { byID[$0.id] })
        }
    }

    private func calendarRow(_ calendar: CalendarInfo, shown: Bool, position: Int?) -> some View {
        let swatch = CalendarBlockContent.swatch(calendar.color)
        let activate: (CalendarVisibility.Click) -> Void = { click in
            CalendarVisibility.click(calendar, click, in: section)
        }
        return nativeRow(
            title: calendar.title, isOn: shown, rowID: .calendar(calendar.id), position: position,
            paddingClick: inSidebar ? activate : nil
        ) {
            activate(inSidebar ? CalendarVisibility.click(for: NSApp.currentEvent) : .plain)
        } mark: {
            CalendarSwatchDot(swatch: swatch)
        }
    }

    @ViewBuilder private func kindRow(_ kind: CalendarHaloKind, position: Int?) -> some View {
        if !inSidebar {
            nativeRow(
                title: kind.pluralTitle, isOn: section.settings.haloKinds.contains(kind), rowID: .kind(kind),
                position: position
            ) {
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

    private func nativeRow(
        title: String, isOn: Bool, rowID: CalendarListKeyboardNavigation.RowID, position: Int?,
        paddingClick: ((CalendarVisibility.Click) -> Void)? = nil,
        toggle: @escaping () -> Void, @ViewBuilder mark: () -> some View
    ) -> some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            CalendarVisibilityCheckbox(
                title: title, isOn: isOn, toggle: toggle, keyboardNavigation: keyboardNavigation,
                rowID: rowID, position: position
            )
            .fixedSize(horizontal: false, vertical: true)
            mark()
                .allowsHitTesting(false)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, HaloTokens.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // The native checkbox receives its own clicks. The background covers the rest of the row.
            if let paddingClick {
                CalendarSidebarPadding(activate: paddingClick)
                    .accessibilityHidden(true)
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggle)
                    .accessibilityHidden(true)
            }
        }
        .modifier(CalendarRowHover(reduceMotion: section.model.reduceMotion))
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

/// Reads the mouse-down event directly while leaving checkbox focus and activation to AppKit.
private struct CalendarSidebarPadding: NSViewRepresentable {
    let activate: (CalendarVisibility.Click) -> Void

    func makeNSView(context: Context) -> HitView { HitView() }

    func updateNSView(_ view: HitView, context: Context) {
        view.activate = activate
    }

    final class HitView: NSView {
        var activate: ((CalendarVisibility.Click) -> Void)?
        private var pressed: CalendarVisibility.Click?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            pressed = nil
        }

        override func mouseDown(with event: NSEvent) {
            pressed = contains(event) ? CalendarVisibility.click(for: event) : nil
        }

        override func mouseDragged(with event: NSEvent) {
            if !contains(event) { pressed = nil }
        }

        override func mouseUp(with event: NSEvent) {
            let click = pressed
            pressed = nil
            guard let click, contains(event) else { return }
            activate?(click)
        }

        private func contains(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            // The hosting view can report a visible rectangle larger than this row.
            return bounds.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil))
        }
    }
}

/// Moves focus between the hidden list's native controls in their rendered order, once per opening.
@MainActor final class CalendarListKeyboardNavigation {
    enum RowID: Hashable {
        case calendar(String)
        case kind(CalendarHaloKind)
    }

    private struct Row {
        weak var button: NSButton?
        var position: Int
    }

    private var rows: [RowID: Row] = [:]
    private var assignedInitialFocus = false
    private var active = true

    fileprivate func register(_ button: CalendarHiddenListCheckbox) {
        guard active, let window = button.window, let rowID = button.rowID, let position = button.position else {
            return
        }
        rows[rowID] = Row(button: button, position: position)
        if window.firstResponder === button { assignedInitialFocus = true }
        if !assignedInitialFocus, position == 0, window.makeFirstResponder(button) {
            assignedInitialFocus = true
        }
    }

    fileprivate func unregister(_ button: CalendarHiddenListCheckbox) {
        guard let rowID = button.rowID, rows[rowID]?.button === button else { return }
        rows.removeValue(forKey: rowID)
    }

    fileprivate func didFocus() { assignedInitialFocus = true }

    fileprivate func move(from button: NSButton, by offset: Int) {
        guard active, let window = button.window else { return }
        let controls = rows.values.filter { $0.button?.window === window }
            .sorted { $0.position < $1.position }.compactMap(\.button)
        guard let current = controls.firstIndex(where: { $0 === window.firstResponder }),
            controls[current] === button
        else { return }
        let next = max(0, min(controls.count - 1, current + offset))
        window.makeFirstResponder(controls[next])
    }

    func invalidate() {
        active = false
        rows.removeAll()
    }
}

private final class CalendarHiddenListCheckbox: NSButton {
    weak var keyboardNavigation: CalendarListKeyboardNavigation?
    var rowID: CalendarListKeyboardNavigation.RowID?
    var position: Int?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { keyboardNavigation?.didFocus() }
        return accepted
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            keyboardNavigation?.unregister(self)
        } else {
            keyboardNavigation?.register(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        if flags.isEmpty, event.keyCode == 125 || event.keyCode == 126 {
            keyboardNavigation?.move(from: self, by: event.keyCode == 125 ? 1 : -1)
            return
        }
        super.keyDown(with: event)
    }
}

/// A native checkbox keeps its own focus and Space action in a calendar list.
private struct CalendarVisibilityCheckbox: NSViewRepresentable {
    let title: String
    let isOn: Bool
    let toggle: () -> Void
    let keyboardNavigation: CalendarListKeyboardNavigation?
    let rowID: CalendarListKeyboardNavigation.RowID
    let position: Int?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        guard let keyboardNavigation else {
            return cuttingTitle(
                NSButton(checkboxWithTitle: title, target: context.coordinator, action: #selector(Coordinator.press)))
        }
        let button = CalendarHiddenListCheckbox(
            checkboxWithTitle: title, target: context.coordinator, action: #selector(Coordinator.press))
        button.keyboardNavigation = keyboardNavigation
        button.rowID = rowID
        button.position = position
        return cuttingTitle(button)
    }

    /// A long name ends in an ellipsis (the tooltip has it whole): a checkbox as wide as its title pushed every row of
    /// the hidden list out of the popover.
    private func cuttingTitle(_ button: NSButton) -> NSButton {
        button.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        button.state = isOn ? .on : .off
        button.toolTip = isOn ? "Hide \(title)" : "Show \(title)"
        context.coordinator.toggle = toggle
        if let button = button as? CalendarHiddenListCheckbox {
            button.position = position
            keyboardNavigation?.register(button)
        }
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
