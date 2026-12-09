import SwiftUI

/// How a picker popover closes (add-date-picker D6): Apply (Return, a closing click or chip, Remove Date), Cancel
/// (Esc, the Cancel button) or a click outside, which counts as Cancel.
enum DatePickerClose: Equatable, Sendable {
    case apply, cancel, outside
}

/// The popover's body (add-date-picker D1, D7 to D10): the typed line with its preview, the chips, the range line,
/// the month grid, the time row and the footer, each part a fixed height so nothing resizes the popover. It draws no
/// background: the system popover material runs under it and the arrow as one shape (D6).
struct DatePickerContent: View {
    @Binding var state: DatePickerState
    /// Apply or Cancel; the presenter reads `state.applyValue` on `.apply`.
    let close: @MainActor (DatePickerClose) -> Void
    /// The shown month changed, so the presenter asks for its marks.
    let monthChanged: @MainActor () -> Void

    @FocusState private var typedFocused: Bool
    @FocusState private var gridFocused: Bool
    @FocusState private var timeFocused: Bool
    @State private var settleTask: Task<Void, Never>?

    private var colors: PickerColors { PickerColors(highContrast: state.increaseContrast) }

    var body: some View {
        VStack(alignment: .leading, spacing: DatePickerLayout.gap) {
            typedLine
                .frame(height: DatePickerLayout.typedLineHeight)
            previewLine
                .frame(
                    maxWidth: .infinity, minHeight: DatePickerLayout.previewHeight,
                    maxHeight: DatePickerLayout.previewHeight, alignment: .topLeading)
            chips
                .frame(
                    maxWidth: .infinity, minHeight: DatePickerLayout.chipsHeight,
                    maxHeight: DatePickerLayout.chipsHeight, alignment: .topLeading)
            if state.mode == .range {
                Text(state.rangeLine ?? " ")
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(colors(HaloTokens.Color.ink))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: DatePickerLayout.rangeLineHeight, alignment: .leading)
            }
            grid
                .frame(maxWidth: .infinity)
            if state.showsTimeRow {
                DatePickerTimeField(state: $state, focused: $timeFocused, submit: apply, committed: announce)
                    .frame(height: DatePickerLayout.timeRowHeight + DatePickerLayout.timeErrorHeight)
            }
            footer
                .frame(height: DatePickerLayout.footerHeight)
        }
        .padding(DatePickerLayout.inset)
        .frame(
            width: DatePickerLayout.width, height: DatePickerLayout.contentHeight(for: state.mode), alignment: .top
        )
        .defaultFocus($typedFocused, true)
        .onExitCommand { close(.cancel) }
        .onChange(of: state.displayedMonth.interval.start) { monthChanged() }
        .onDisappear { settleTask?.cancel() }
    }

    // MARK: Typed line (D10)

    private var typedLine: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        return TextField(
            state.typedPlaceholder,
            text: Binding(get: { state.typedText }, set: { edit($0) }),
            prompt: Text(state.typedPlaceholder).foregroundStyle(colors(HaloTokens.Color.ink2))
        )
        .textFieldStyle(.plain)
        .haloTextStyle(HaloTokens.Typography.body)
        .foregroundStyle(colors(HaloTokens.Color.ink))
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .frame(maxHeight: .infinity)
        .background(colors(HaloTokens.Color.surface), in: shape)
        .overlay { shape.strokeBorder(colors(HaloTokens.Color.border), lineWidth: 1) }
        .focused($typedFocused)
        .onSubmit(apply)
        .onKeyPress(.downArrow) {
            gridFocused = true
            return .handled
        }
        .accessibilityLabel(state.mode == .range ? "Type a range" : "Type a date")
        .accessibilityIdentifier(DatePickerIdentifier.typedLine)
    }

    @ViewBuilder
    private var previewLine: some View {
        switch state.preview {
        case .none:
            if let cue = state.rangeSelectionCue {
                previewText(cue, color: HaloTokens.Color.ink2)
            } else {
                Color.clear
            }
        case .resolved(let text):
            previewText(text, color: HaloTokens.Color.ink2)
        case .pending(let last):
            previewText(last ?? state.typedPlaceholder, color: HaloTokens.Color.ink3)
                .accessibilityHidden(true)
        case .unreadable(let message):
            InlineError(message: message)
        }
    }

    private func previewText(_ text: String, color: ColorToken) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(colors(color))
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Chips (D10)

    private var chips: some View {
        ChipFlow {
            ForEach(state.chips, id: \.self) { chip in
                Button {
                    handle(state.chooseChip(chip))
                } label: {
                    Text(chip.title)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .fixedSize()
                }
                .buttonStyle(
                    PickerButtonStyle(
                        isSelected: state.isSelected(chip), isHovered: state.hoveredChip == chip,
                        onHover: { inside in hoverChip(chip, inside) }, outlined: true, height: 24,
                        highContrast: state.increaseContrast, reduceMotion: state.reduceMotion)
                )
                .accessibilityAddTraits(state.isSelected(chip) ? .isSelected : [])
                .accessibilityIdentifier(DatePickerIdentifier.chip(chip))
            }
        }
    }

    private func hoverChip(_ chip: DatePickerState.Chip, _ inside: Bool) {
        if inside {
            state.hoveredChip = chip
        } else if state.hoveredChip == chip {
            state.hoveredChip = nil
        }
    }

    // MARK: Grid (D7, D8)

    private var grid: some View {
        var model = state.gridModel
        if !gridFocused { model.focusedDay = nil }
        return DatePickerMonthGrid(
            model: model,
            select: { day, modifiers in
                handle(state.select(day: day, extending: modifiers.contains(.shift)))
            },
            drag: state.mode == .range ? drag : nil,
            page: { state.page(by: $0) },
            hover: { state.hoveredDay = $0 },
            focus: $gridFocused,
            onKey: gridKey
        )
    }

    private func drag(_ phase: DatePickerMonthGrid.DragPhase, _ day: Date) {
        switch phase {
        case .began: state.beginDrag(at: day)
        case .changed: state.drag(to: day)
        case .ended:
            state.drag(to: day)
            state.endDrag()
        }
    }

    private func gridKey(_ press: KeyPress) -> KeyPress.Result {
        let extending = press.modifiers.contains(.shift)
        let moves: [KeyEquivalent: CalendarGrid.Move] = [
            .leftArrow: .left, .rightArrow: .right, .upArrow: .up, .downArrow: .down,
        ]
        if let move = moves[press.key] {
            if extending && state.mode == .range { state.extend(move) } else { state.move(move) }
            return .handled
        }
        switch press.key {
        case .pageUp: state.page(by: -1)
        case .pageDown: state.page(by: 1)
        case .space: handle(state.select(day: state.focusedDay, extending: extending))
        default:
            guard press.characters.lowercased() == "t", press.modifiers.subtracting(.shift).isEmpty else {
                return .ignored
            }
            handle(state.goToToday())
        }
        return .handled
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            if state.showsRemoveDate {
                Button(DatePickerState.removeDateTitle) { handle(state.removeDate()) }
                    .buttonStyle(HaloButtonStyle(.plain))
                    .accessibilityIdentifier(DatePickerIdentifier.removeDate)
            }
            Spacer(minLength: 0)
            Button("Cancel") { close(.cancel) }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(HaloButtonStyle(.secondary))
                .accessibilityIdentifier(DatePickerIdentifier.cancel)
            Button("Apply", action: apply)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(HaloButtonStyle(.primary))
                .disabled(!state.isApplyEnabled)
                .accessibilityLabel(state.applyAccessibilityLabel)
                .accessibilityIdentifier(DatePickerIdentifier.apply)
        }
    }

    // MARK: Actions

    private func handle(_ outcome: DatePickerState.Outcome) {
        if outcome == .apply { close(.apply) }
    }

    /// Return or Apply: applies the current value, or shows the unreadable message (or the time error) at once,
    /// announces it and stays open.
    private func apply() {
        settleTask?.cancel()
        let outcome = state.pressReturn()
        if outcome == .stay {
            if let text = state.takeAnnouncement(at: Date()) {
                post(text)
            } else if case .unreadable(let message) = state.preview {
                post(message)
            }
        }
        handle(outcome)
    }

    /// An edit of the typed line, then the 500 ms settle that shows an unreadable message and announces the result
    /// (D10, D14), so nothing flickers or chatters per keystroke.
    private func edit(_ text: String) {
        state.type(text, at: Date())
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(DatePickerState.settleDelay))
            guard !Task.isCancelled else { return }
            state.settle(at: Date())
            announce()
        }
    }

    private func announce() {
        guard let text = state.takeAnnouncement(at: Date()) else { return }
        post(text)
    }

    private func post(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}
