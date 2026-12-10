import HaloCore
import SwiftUI

/// The shared date field (add-date-picker D12): the calendar symbol and the value in words ("Today, 2:30 PM"),
/// DESIGN.md Inputs, wrapping rather than cutting, opening the picker popover by click, Space, Return, Down Arrow or a
/// typed character (D7). An optional field shows its placeholder in ink-2 when empty and clears with Delete. Each
/// change it makes registers an Undo unless the caller journals its own edits. A field that owns Undo is disabled
/// until its window supplies an undo manager.
public struct DateField: View {
    private let label: String
    private let value: Binding<Date?>
    private let mode: DatePickerState.Mode
    private let timeZone: TimeZone?
    private let isOptional: Bool
    private let placeholder: String
    private let preference: DateResolver.Preference
    private let minWidth: CGFloat?
    private let isInvalid: Bool
    private let isDisabled: Bool
    private let registersUndo: Bool
    private let context: DatePickerContext
    private let marks: (DateInterval) -> Set<Date>
    private let focus: FocusState<Bool>.Binding?
    private let showsHover: Bool
    private let showsFocus: Bool

    @Environment(\.undoManager) private var undoManager
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var ownFocus: Bool
    @State private var pointerInside = false
    @State private var isPresented = false
    @State private var picker: DatePickerState

    /// A field that always holds a date. `mode` is `.date` or `.dateAndTime`; `timeZone` is the value's own zone
    /// when it is not the Mac's. `isHovered` and `isFocused` draw those states without a pointer or focus
    /// (fixtures).
    public init(
        _ label: String, selection: Binding<Date>, mode: DatePickerState.Mode = .dateAndTime,
        timeZone: TimeZone? = nil, preference: DateResolver.Preference = .upcoming, minWidth: CGFloat? = nil,
        isInvalid: Bool = false, isDisabled: Bool = false, registersUndo: Bool = true,
        context: DatePickerContext = .system, marks: @escaping (DateInterval) -> Set<Date> = { _ in [] },
        focus: FocusState<Bool>.Binding? = nil, isHovered: Bool = false, isFocused: Bool = false
    ) {
        self.init(
            label,
            value: Binding(
                get: { selection.wrappedValue }, set: { if let date = $0 { selection.wrappedValue = date } }),
            mode: mode, timeZone: timeZone, isOptional: false, placeholder: DateEntryFormat.defaultPlaceholder,
            preference: preference, minWidth: minWidth, isInvalid: isInvalid, isDisabled: isDisabled,
            registersUndo: registersUndo, context: context, marks: marks, focus: focus, isHovered: isHovered,
            isFocused: isFocused)
    }

    /// An optional field (DATE ENTRY: due dates start empty): the placeholder when empty, Remove Date in the
    /// popover and Delete on the field when it has a value.
    public init(
        _ label: String, selection: Binding<Date?>, placeholder: String = DateEntryFormat.defaultPlaceholder,
        mode: DatePickerState.Mode = .dateAndTime, timeZone: TimeZone? = nil,
        preference: DateResolver.Preference = .upcoming, minWidth: CGFloat? = nil, isInvalid: Bool = false,
        isDisabled: Bool = false, registersUndo: Bool = true, context: DatePickerContext = .system,
        marks: @escaping (DateInterval) -> Set<Date> = { _ in [] }, focus: FocusState<Bool>.Binding? = nil,
        isHovered: Bool = false, isFocused: Bool = false
    ) {
        self.init(
            label, value: selection, mode: mode, timeZone: timeZone, isOptional: true, placeholder: placeholder,
            preference: preference, minWidth: minWidth, isInvalid: isInvalid, isDisabled: isDisabled,
            registersUndo: registersUndo, context: context, marks: marks, focus: focus, isHovered: isHovered,
            isFocused: isFocused)
    }

    private init(
        _ label: String, value: Binding<Date?>, mode: DatePickerState.Mode, timeZone: TimeZone?, isOptional: Bool,
        placeholder: String, preference: DateResolver.Preference, minWidth: CGFloat?, isInvalid: Bool,
        isDisabled: Bool, registersUndo: Bool, context: DatePickerContext,
        marks: @escaping (DateInterval) -> Set<Date>, focus: FocusState<Bool>.Binding?, isHovered: Bool,
        isFocused: Bool
    ) {
        precondition(mode != .range, "a range is picked with dateRangePickerPopover")
        self.label = label
        self.value = value
        self.mode = mode
        self.timeZone = timeZone
        self.isOptional = isOptional
        self.placeholder = placeholder
        self.preference = preference
        self.minWidth = minWidth
        self.isInvalid = isInvalid
        self.isDisabled = isDisabled
        self.registersUndo = registersUndo
        self.context = context
        self.marks = marks
        self.focus = focus
        self.showsHover = isHovered
        self.showsFocus = isFocused
        _picker = State(
            initialValue: DatePickerState(
                mode: mode, value: value.wrappedValue, timeZone: timeZone, isOptional: isOptional,
                preference: preference, now: context.now(), calendar: context.calendar()))
    }

    // MARK: Words (D12)

    private var missingUndoManager: Bool { registersUndo && undoManager == nil }
    private var disabled: Bool { isDisabled || !isEnabled || missingUndoManager }
    private var focusBinding: FocusState<Bool>.Binding { focus ?? $ownFocus }

    private var words: String? {
        guard let date = value.wrappedValue else { return nil }
        let calendar = context.calendar()
        return DateEntryFormat.text(
            date, hasTime: mode == .dateAndTime, timeZone: timeZone ?? calendar.timeZone, calendar: calendar,
            now: context.now())
    }

    private var accessibilityValue: String {
        let calendar = context.calendar()
        return DateEntryFormat.accessibilityValue(
            value.wrappedValue, hasTime: mode == .dateAndTime, timeZone: timeZone ?? calendar.timeZone,
            calendar: calendar, now: context.now(), placeholder: placeholder)
    }

    // MARK: Body

    public var body: some View {
        let colors = PickerColors(highContrast: context.increaseContrast())
        let reduceMotion = context.reduceMotion()
        let hovered = !disabled && (showsHover || pointerInside)
        let focused = !disabled && (showsFocus || focusBinding.wrappedValue)
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        let words = self.words
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs) {
            Image(systemName: "calendar")
                .foregroundStyle(colors(HaloTokens.Color.ink2))
            Text(words ?? placeholder)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(colors(words == nil || disabled ? HaloTokens.Color.ink2 : HaloTokens.Color.ink))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .padding(.vertical, (DatePickerLayout.fieldMinHeight - HaloTokens.Typography.body.lineHeight) / 2)
        .frame(minWidth: minWidth, minHeight: DatePickerLayout.fieldMinHeight, alignment: .leading)
        .background(colors(hovered ? HaloTokens.Color.sunken : HaloTokens.Color.surface), in: shape)
        .overlay {
            shape.strokeBorder(colors(isInvalid ? HaloTokens.Color.error : HaloTokens.Color.border), lineWidth: 1)
        }
        .overlay {
            if focused {
                shape.strokeBorder(colors(HaloTokens.Color.graphite).opacity(0.5), lineWidth: 3).padding(-3)
            }
        }
        .quietHoverAnimation(hovered, reduceMotion: reduceMotion)
        .contentShape(shape)
        .onHover { pointerInside = $0 }
        .onTapGesture { open(typing: nil) }
        .focusable(!disabled, interactions: .edit)
        .focused(focusBinding)
        .focusEffectDisabled()
        .onKeyPress(phases: .down, action: key)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(missingUndoManager ? "Date editing requires Undo." : DateEntryFormat.fieldHint)
        .accessibilityAction { open(typing: nil) }
        .disabled(disabled)
        .datePickerPopover(
            isPresented: $isPresented, state: $picker, context: context, marks: marks, focus: focusBinding,
            onApply: change(to:))
    }

    // MARK: Keys (D7)

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard !disabled else { return .ignored }
        switch press.key {
        case .space, .return, .downArrow:
            open(typing: nil)
            return .handled
        // AppKit can deliver the keyboard's backward Delete as DEL instead of SwiftUI's .delete.
        case .delete, .deleteForward, KeyEquivalent("\u{7F}"):
            guard isOptional, value.wrappedValue != nil,
                press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty
            else { return .ignored }
            change(to: nil)
            return .handled
        default:
            // A printable character opens the popover with it in the typed line; chords and controls pass on.
            guard press.modifiers.subtracting(.shift).isEmpty,
                let scalar = press.characters.unicodeScalars.first,
                !CharacterSet.controlCharacters.contains(scalar),
                !CharacterSet.whitespacesAndNewlines.contains(scalar),
                scalar.properties.generalCategory != .privateUse
            else { return .ignored }
            open(typing: press.characters)
            return .handled
        }
    }

    // MARK: Opening and changes

    /// Builds the picker on the field's value at the context's `now` and opens it; a typed character starts the
    /// typed line (D6 "Focus in").
    private func open(typing characters: String?) {
        guard !disabled else { return }
        var state = DatePickerState(
            mode: mode, value: value.wrappedValue, timeZone: timeZone, isOptional: isOptional,
            preference: preference, now: context.now(), calendar: context.calendar())
        if let characters { state.type(characters) }
        picker = state
        focusBinding.wrappedValue = true
        isPresented = true
    }

    /// Sets the value (Apply, Remove Date, Delete) and registers its Undo, named "Change Date" or "Remove Date".
    private func change(to new: Date?) {
        guard !disabled, new != nil || isOptional else { return }
        let manager = undoManager
        guard !registersUndo || manager != nil else { return }
        let old = value.wrappedValue
        guard new != old else { return }
        value.wrappedValue = new
        guard registersUndo, let manager else { return }
        DateFieldUndo.register(
            manager, value: value, restore: old, redo: new, name: new == nil ? "Remove Date" : "Change Date")
    }
}

/// The field's Undo: one action per change, which registers its own Redo when undone.
@MainActor enum DateFieldUndo {
    static func register(
        _ undoManager: UndoManager, value: Binding<Date?>, restore: Date?, redo: Date?, name: String
    ) {
        let undo: @MainActor () -> Void = { [weak undoManager] in
            guard let undoManager else { return }
            value.wrappedValue = restore
            register(undoManager, value: value, restore: redo, redo: restore, name: name)
        }
        undoManager.registerUndo(withTarget: Target.shared) { _ in
            MainActor.assumeIsolated { undo() }
        }
        undoManager.setActionName(name)
    }

    /// The undo manager's target: actions are closures, so one shared object serves every registration.
    private final class Target: NSObject, Sendable {
        static let shared = Target()
    }
}
