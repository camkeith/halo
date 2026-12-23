import SwiftUI

/// The palette (Command-K) and the quick switcher (Command-O) as drawn (design.md D10): a field in SF Pro 15 over
/// 32 pt rows, `paletteWidth` wide, on an opaque `surface` with the xl radius and the popover shadow, because its
/// list scrolls and glass never goes on scrolling content. Up, Down, Return and Escape go to
/// `CommandOverlayState.handle(_:)`; the caller applies the effect.
public struct CommandOverlay: View {
    @State private var model: CommandOverlayState
    @FocusState private var fieldFocused: Bool
    private let onEffect: @MainActor (CommandOverlayState.Effect) -> Void

    private static let visibleRows: CGFloat = 9

    public init(
        mode: CommandOverlayState.Mode, context: PaletteContext, catalog: OverlayCatalog,
        onEffect: @escaping @MainActor (CommandOverlayState.Effect) -> Void
    ) {
        _model = State(initialValue: CommandOverlayState(mode: mode, context: context, catalog: catalog))
        self.onEffect = onEffect
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Image(systemName: model.mode == .palette ? "command" : "magnifyingglass")
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .accessibilityHidden(true)
                TextField(
                    model.prompt, text: Binding(get: { model.text }, set: { model.setText($0) }),
                    prompt: Text(model.prompt).foregroundStyle(HaloTokens.Color.ink3.color)
                )
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(HaloTokens.Color.ink.color)
                .focused($fieldFocused)
                .accessibilityLabel(model.mode == .palette ? "Command palette" : "Open quickly")
                .onKeyPress(.upArrow) { send(.up) }
                .onKeyPress(.downArrow) { send(.down) }
                .onKeyPress(.return) { send(.returnKey) }
                .onKeyPress(.escape) { send(.escape) }
            }
            .padding(.horizontal, HaloTokens.Spacing.lg)
            .padding(.vertical, HaloTokens.Spacing.md)
            if !model.rows.isEmpty {
                HaloTokens.Color.rule.color.frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                                OverlayRowView(row: row, selected: index == model.selection)
                                    .id(row.id)
                                    .onTapGesture { onEffect(model.run(row)) }
                            }
                        }
                        .padding(.vertical, HaloTokens.Spacing.xs)
                    }
                    .frame(maxHeight: HaloTokens.Layout.compactRow * Self.visibleRows + HaloTokens.Spacing.sm)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: model.selection) {
                        if let row = model.selectedRow { proxy.scrollTo(row.id) }
                    }
                }
            }
        }
        .frame(width: HaloTokens.Layout.paletteWidth)
        .background(HaloTokens.Color.surface.color, in: shape)
        .clipShape(shape)
        // A 1 pt edge, as system popovers draw one: in Lydite the shadow alone does not part the panel from the
        // content behind it.
        .overlay { shape.strokeBorder(HaloTokens.Color.rule.color, lineWidth: 1) }
        .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 8)
        .onAppear { fieldFocused = true }
        .task { await takeKeyboard() }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    /// macOS drops a request for the keyboard while the window still settles another one (a list that was just clicked, a
    /// section that just opened), so the field asks again during its first second.
    private func takeKeyboard() async {
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            if !fieldFocused { fieldFocused = true }
        }
    }

    private func send(_ key: CommandOverlayState.Key) -> KeyPress.Result {
        let effect = model.handle(key)
        onEffect(effect)
        return .handled
    }
}

/// One 32 pt row: the title in ink, optional secondary text in ink-2, and the shortcut hint in Martian Mono 11 on
/// the trailing edge. Hover uses a lighter neutral selection fill than keyboard selection.
private struct OverlayRowView: View {
    let row: OverlayRow
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            Text(row.title)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(1)
            if let secondary = row.secondary {
                Text(secondary)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .lineLimit(1)
            }
            Spacer(minLength: HaloTokens.Spacing.sm)
            if let hint = row.hint {
                Text(hint)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.lg)
        .frame(height: HaloTokens.Layout.compactRow)
        .background {
            if selected || hovering {
                RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                    .fill(HaloTokens.Color.selection.color.opacity(selected ? 1 : 0.6))
                    .padding(.horizontal, HaloTokens.Spacing.xs)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
