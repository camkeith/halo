import AppKit
import HaloCore
import SwiftUI

/// The voice command panel (add-voice-commands D6, D7): what Halo heard, how far it is, the result, what to check, and
/// the buttons. Nothing in it is gold, and nothing moves but the words that arrive.
public struct CommandPanelView: View {
    public struct Actions {
        public var perform: @MainActor (CommandPanelState.Button) -> Void
        public var edit: @MainActor () -> Void
        /// The height the panel needs, when it changes.
        public var resize: @MainActor (CGFloat) -> Void

        public init(
            perform: @escaping @MainActor (CommandPanelState.Button) -> Void = { _ in },
            edit: @escaping @MainActor () -> Void = {}, resize: @escaping @MainActor (CGFloat) -> Void = { _ in }
        ) {
            self.perform = perform
            self.edit = edit
            self.resize = resize
        }
    }

    private let state: CommandPanelState
    @Binding private var instruction: String
    private let actions: Actions
    /// A fixed time for the clock (snapshots); nil counts.
    private let now: Date?
    @State private var headerHeight: CGFloat = 0
    @State private var bodyHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var hovering = false
    @FocusState private var fieldFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    public init(state: CommandPanelState, instruction: Binding<String>, actions: Actions = Actions(), now: Date? = nil)
    {
        self.state = state
        _instruction = instruction
        self.actions = actions
        self.now = now
    }

    /// Gives the command's field in `window` the keyboard, for a typed command. SwiftUI's own request from `onAppear` can
    /// be lost (it is in a process where other windows ask for the focus too), so the panel does not wait for it. False
    /// when no field is shown.
    @discardableResult public static func focusField(in window: NSWindow) -> Bool {
        if (window.firstResponder as? NSTextView)?.isEditable == true { return true }
        window.contentView?.layoutSubtreeIfNeeded()
        guard let field = field(in: window.contentView) else { return false }
        return window.makeFirstResponder(field)
    }

    private static func field(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if (view as? NSTextField)?.isEditable == true || (view as? NSTextView)?.isEditable == true { return view }
        for child in view.subviews { if let field = field(in: child) { return field } }
        return nil
    }

    private var highContrast: Bool { contrast == .increased }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Its whole height, whatever the window has: the window follows this height, so a header cut to fit a lower
            // window would make the two chase each other without end.
            header
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { headerHeight = $0 })
            ScrollView {
                result
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, HaloTokens.Spacing.lg)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { bodyHeight = $0 })
            }
            .frame(maxHeight: bodyHeight)
            .scrollBounceBehavior(.basedOnSize)
            footer
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { footerHeight = $0 })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HaloTokens.Color.surface.color(highContrast: highContrast))
        .clipShape(RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous))
        .overlay {
            if highContrast {
                RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
                    .strokeBorder(HaloTokens.Color.border.color(highContrast: true), lineWidth: 1)
            }
        }
        .transaction { $0.animation = nil }
        .onChange(of: headerHeight + bodyHeight + footerHeight, initial: true) { _, height in
            if headerHeight > 0, footerHeight > 0 { actions.resize(height) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice command")
    }

    // MARK: What Halo heard

    private var header: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if state.showsField {
                TextField(
                    state.content == .typing ? "Type what to do" : "Say or type what to do", text: $instruction,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .focused($fieldFocused)
                .onAppear { fieldFocused = true }
                // Give a Command… in a panel whose field is already open.
                .onChange(of: state.content == .typing) { if state.content == .typing { fieldFocused = true } }
                .modifier(InstructionShape(fill: HaloTokens.Color.sunken, highContrast: highContrast))
                .accessibilityLabel("Command")
            } else {
                SwiftUI.Button(action: actions.edit) {
                    Text(verbatim: instruction)
                        .haloTextStyle(HaloTokens.Typography.readingHuman)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(
                            InstructionShape(
                                fill: hovering ? HaloTokens.Color.sunken : nil, highContrast: highContrast))
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Edit the command")
                .accessibilityLabel("Command: \(instruction)")
                .accessibilityHint("Edit the command and run it again")
            }
            if case .working(let phase, _) = state.content {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Text(phase.text).haloTextStyle(HaloTokens.Typography.callout)
                    if let startedAt = state.startedAt { clock(startedAt) }
                }
                .foregroundStyle(HaloTokens.Color.ink2.color(highContrast: highContrast))
                .padding(.horizontal, HaloTokens.Spacing.lg)
            }
        }
        .foregroundStyle(HaloTokens.Color.ink.color(highContrast: highContrast))
        .padding(.top, HaloTokens.Spacing.sm)
        .padding(.bottom, HaloTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func clock(_ start: Date) -> some View {
        Group {
            if let now {
                Text(Self.elapsed(from: start, to: now))
            } else {
                TimelineView(.periodic(from: start, by: 1)) { Text(Self.elapsed(from: start, to: $0.date)) }
            }
        }
        .haloTextStyle(HaloTokens.Typography.monoTimer)
        .accessibilityHidden(true)
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: The result

    @ViewBuilder private var result: some View {
        switch state.content {
        case .typing:
            Text(state.typingHint)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color(highContrast: highContrast))
                .fixedSize(horizontal: false, vertical: true)
        case .working(_, let body): content(body)
        case .result(let body): content(body)
        case .stopped(let body):
            if let body { content(body) } else { message("Stopped before anything was written.") }
        case .withheld(let body):
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                message(CommandPanelState.withheldText)
                content(body)
            }
        case .message(let text): message(text.text)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink.color(highContrast: highContrast))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func content(_ body: CommandPanelState.Body) -> some View {
        switch body {
        case .blocks(let blocks):
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .text(let text): machine(text)
                    case .table(let header, let rows):
                        CommandTableView(header: header, rows: rows, highContrast: highContrast)
                    }
                }
            }
        case .difference(let runs):
            Text(marked(runs))
                .haloTextStyle(HaloTokens.Typography.readingMachine)
                .foregroundStyle(HaloTokens.Color.ink.color(highContrast: highContrast))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: Self.spoken(runs)))
        case .sideBySide(let original, let proposed):
            HStack(alignment: .top, spacing: HaloTokens.Spacing.lg) {
                version("Before", original, ink: HaloTokens.Color.ink2)
                version("After", proposed, ink: HaloTokens.Color.ink)
            }
        }
    }

    private func machine(_ text: String, ink: ColorToken = HaloTokens.Color.ink) -> some View {
        Text(verbatim: text)
            .haloTextStyle(HaloTokens.Typography.readingMachine)
            .foregroundStyle(ink.color(highContrast: highContrast))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func version(_ title: String, _ text: String, ink: ColorToken) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color(highContrast: highContrast))
                .accessibilityAddTraits(.isHeader)
            machine(text, ink: ink)
        }
    }

    /// Added words are underlined and removed ones struck through, so no color carries the meaning.
    private func marked(_ runs: [CommandDiff.Run]) -> AttributedString {
        var text = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            switch run.kind {
            case .unchanged: break
            case .inserted: piece.underlineStyle = .single
            case .removed:
                piece.strikethroughStyle = .single
                piece.foregroundColor = HaloTokens.Color.ink3.color(highContrast: highContrast)
            }
            text.append(piece)
        }
        return text
    }

    static func spoken(_ runs: [CommandDiff.Run]) -> String {
        runs.map { run in
            let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return switch run.kind {
            case .unchanged: text
            case .removed: "Removed: \(text)."
            case .inserted: "Inserted: \(text)."
            }
        }
        .filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Checks and buttons

    private var footer: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            let lines =
                CommandPanelState.lines(state.warnings, kind: state.kind, source: state.source)
                + [state.refusal?.text].compactMap(\.self)
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in warning(line) }
                }
            }
            HStack(spacing: HaloTokens.Spacing.xs) {
                ForEach(state.buttons, id: \.self) { button in
                    SwiftUI.Button(state.title(button)) { actions.perform(button) }
                        .buttonStyle(HaloButtonStyle(state.isPrimary(button) ? .primary : .plain))
                        .disabled((button == .accept && !state.canAccept) || (button == .run && !state.canRun))
                        .help(state.help(button))
                }
            }
            // A plain button has no edge, so its words line up with the text above.
            .padding(.leading, state.buttons.first.map(state.isPrimary) == true ? 0 : -HaloTokens.Spacing.md)
        }
        .padding(.horizontal, HaloTokens.Spacing.lg)
        .padding(.top, HaloTokens.Spacing.md)
        .padding(.bottom, HaloTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func warning(_ line: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(HaloTokens.Color.warning.color(highContrast: highContrast))
                .accessibilityHidden(true)
            Text(verbatim: line)
                .foregroundStyle(HaloTokens.Color.ink.color(highContrast: highContrast))
                .fixedSize(horizontal: false, vertical: true)
        }
        .haloTextStyle(HaloTokens.Typography.callout)
    }

}

private struct InstructionShape: ViewModifier {
    let fill: ColorToken?
    let highContrast: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .padding(.vertical, HaloTokens.Spacing.xs)
            .background(
                fill.map { AnyShapeStyle($0.color(highContrast: highContrast)) } ?? AnyShapeStyle(.clear),
                in: RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
            )
            .contentShape(Rectangle())
            .padding(.horizontal, HaloTokens.Spacing.sm)
    }
}

/// A table as it arrives, row by row. A wide one scrolls sideways instead of squeezing its columns.
struct CommandTableView: View {
    let header: [String]
    let rows: [[String]]
    let highContrast: Bool

    static let columnWidth: CGFloat = 96

    var body: some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        ViewThatFits(in: .horizontal) {
            grid(columns).frame(minWidth: CGFloat(columns) * Self.columnWidth, maxWidth: .infinity)
            ScrollView(.horizontal) { grid(columns).frame(width: CGFloat(columns) * Self.columnWidth) }
        }
    }

    private func grid(_ columns: Int) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: HaloTokens.Spacing.md, verticalSpacing: HaloTokens.Spacing.xs) {
            GridRow {
                ForEach(0..<columns, id: \.self) { column in
                    Text(verbatim: column < header.count ? header[column] : "")
                        .haloTextStyle(HaloTokens.Typography.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                rule(columns)
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        let cell = column < row.count ? row[column] : ""
                        Text(verbatim: cell)
                            .haloTextStyle(HaloTokens.Typography.readingMachine)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(
                                Text(verbatim: column < header.count ? "\(header[column]): \(cell)" : cell))
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .foregroundStyle(HaloTokens.Color.ink.color(highContrast: highContrast))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func rule(_ columns: Int) -> some View {
        Rectangle()
            .fill((highContrast ? HaloTokens.Color.border : HaloTokens.Color.rule).color(highContrast: highContrast))
            .frame(height: 1)
            .gridCellColumns(columns)
            .accessibilityHidden(true)
    }
}
