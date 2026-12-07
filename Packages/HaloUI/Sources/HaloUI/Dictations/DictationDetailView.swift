import AppKit
import SwiftUI

/// The Dictations detail column (add-dictation-history D10). One AppKit `NSScrollView` fills the column and is its
/// only scroll view; `ground` runs under the toolbar while `automaticallyAdjustsContentInsets` starts the content
/// below it. Its flipped document stack holds a hosted SwiftUI header, the reading `NSTextView` on TextKit 2 (no
/// scroll view of its own, so only the viewport is laid out, even for megabytes of text) and a hosted footer with the
/// hallmark, fineness, controls, progress and notices. Everything is leading-aligned within the 680 pt measure.
public struct DictationDetailView: NSViewRepresentable {
    private let state: DictationDetailState
    private let actions: DictationsActions

    public init(state: DictationDetailState, actions: DictationsActions) {
        self.state = state
        self.actions = actions
    }

    public func makeNSView(context: Context) -> DictationDetailScrollView {
        let view = DictationDetailScrollView()
        view.update(state: state, actions: actions)
        return view
    }

    public func updateNSView(_ view: DictationDetailScrollView, context: Context) {
        view.update(state: state, actions: actions)
    }

    /// Takes all the space offered, so the scroll view fills a pushed destination as it fills a column; its
    /// constraints would otherwise size it to the 680 pt measure plus insets.
    public func sizeThatFits(
        _ proposal: ProposedViewSize, nsView: DictationDetailScrollView, context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// The detail column with no dictation selected: an empty scroll view that fills the column and paints `ground` under
/// the toolbar. The column keeps its one scroll view, so its toolbar section draws the soft edge, not a hard band
/// (fix-main-window-chrome D3, add-dictation-history "Snapshot review").
public struct DictationNoSelectionView: View {
    public init() {}

    public var body: some View {
        ScrollView {}
            .scrollBounceBehavior(.basedOnSize)
            .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
            .accessibilityHidden(true)
    }
}

/// The detail's scroll view. Public so the App's tests can count scroll views in a hosted column.
public final class DictationDetailScrollView: NSScrollView {
    /// The reading text. Never touch its `layoutManager`: that switches the view to TextKit 1.
    public let textView: NSTextView
    private let stack = FlippedStackView()
    private let header = FittingHostingView()
    private let footer = FittingHostingView()
    private var shownText: String?
    private var detailID: String?

    init() {
        textView = ReadingTextView(usingTextLayoutManager: true)
        super.init(frame: .zero)
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = HaloTokens.Color.ground.nsColor
        automaticallyAdjustsContentInsets = true
        borderType = .noBorder

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.setAccessibilityLabel(DictationsCopy.textLabel)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = HaloTokens.Spacing.xl2
        let inset = HaloTokens.Layout.contentInset
        stack.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [header, textView, footer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(view)
        }
        documentView = stack

        var constraints = [
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
        ]
        for view in [header, textView, footer] as [NSView] {
            constraints.append(view.widthAnchor.constraint(lessThanOrEqualToConstant: HaloTokens.Layout.readingMeasure))
            let fill = view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * inset)
            fill.priority = .defaultHigh
            constraints.append(fill)
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { nil }

    func update(state: DictationDetailState, actions: DictationsActions) {
        header.setRoot(AnyView(DictationDetailHeader(state: state)))
        footer.setRoot(AnyView(DictationDetailFooter(state: state, actions: actions)))
        if state.id != detailID {
            detailID = state.id
            contentView.scroll(to: NSPoint(x: 0, y: -contentInsets.top))
            reflectScrolledClipView(contentView)
        }
        guard state.shownText != shownText else { return }
        shownText = state.shownText
        textView.textStorage?.setAttributedString(Self.reading(state.shownText))
        textView.isHidden = state.shownText.isEmpty
        textView.invalidateIntrinsicContentSize()
    }

    /// SF Pro 15/22 in `ink`: dictated words are the user's words (DESIGN.md), so not New York.
    static func reading(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22
        paragraph.maximumLineHeight = 22
        paragraph.paragraphSpacing = HaloTokens.Layout.paragraphGap
        return NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 15),
                .foregroundColor: HaloTokens.Color.ink.nsColor,
                .paragraphStyle: paragraph,
            ])
    }
}

/// A hosted SwiftUI view whose height follows its width: `NSHostingView` reports its ideal (unwrapped) size, so the
/// footer's wrapped controls would be clipped in a narrow column. A measuring controller proposes the real width.
private final class FittingHostingView: NSHostingView<AnyView> {
    private let measure = NSHostingController(rootView: AnyView(EmptyView()))
    private var measuredWidth: CGFloat = -1
    private lazy var height: NSLayoutConstraint = {
        let constraint = heightAnchor.constraint(equalToConstant: 0)
        constraint.isActive = true
        return constraint
    }()

    init() {
        super.init(rootView: AnyView(EmptyView()))
        sizingOptions = []
    }

    @available(*, unavailable)
    required init(rootView: AnyView) { fatalError("init(rootView:) is not used") }

    required init?(coder: NSCoder) { nil }

    func setRoot(_ view: AnyView) {
        rootView = view
        measure.rootView = view
        measuredWidth = -1
        remeasure()
    }

    override func layout() {
        super.layout()
        remeasure()
    }

    private func remeasure() {
        let width = bounds.width
        guard width > 0, width != measuredWidth else { return }
        measuredWidth = width
        let fitted = measure.sizeThatFits(in: CGSize(width: width, height: 100_000))
        if height.constant != ceil(fitted.height) { height.constant = ceil(fitted.height) }
    }
}

/// The stack scrolls from the top.
private final class FlippedStackView: NSStackView {
    override var isFlipped: Bool { true }
}

/// A text view laid out by its stack: its height is TextKit 2's usage bounds (estimated past the viewport).
private final class ReadingTextView: NSTextView {
    override var intrinsicContentSize: NSSize {
        guard let manager = textLayoutManager else { return NSSize(width: NSView.noIntrinsicMetric, height: 0) }
        let height = manager.usageBoundsForTextContainer.height
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(height))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged || newSize.height != intrinsicContentSize.height { invalidateIntrinsicContentSize() }
    }

    override func layout() {
        super.layout()
        if abs(frame.height - intrinsicContentSize.height) > 0.5 { invalidateIntrinsicContentSize() }
    }
}

// MARK: - Header and footer

private struct DictationDetailHeader: View {
    let state: DictationDetailState

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(state.title)
                .haloTextStyle(HaloTokens.Typography.titleMeeting)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                Text(state.time)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                if !state.subtitle.isEmpty {
                    Text("\u{00B7} \(state.subtitle)")
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
            .accessibilityElement(children: .combine)
            if let outcome = state.outcomeLine {
                Text(outcome)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DictationDetailFooter: View {
    let state: DictationDetailState
    let actions: DictationsActions

    @State private var popover = false
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            if state.hallmark != nil || state.finenessLine != nil {
                FlowRow(spacing: HaloTokens.Spacing.md) {
                    if let hallmark = state.hallmark { HallmarkView(text: hallmark) }
                    if let line = state.finenessLine { fineness(line) }
                }
            }
            if let progress = state.progress {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    TranscribingMark()
                    Text(progress)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(progress)
            }
            ForEach(state.notices, id: \.self) { notice in
                line(notice, status: .info)
            }
            if let failure = state.failureLine { line(failure, status: .attention) }
            controls
        }
        .padding(.top, HaloTokens.Spacing.xs)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(DictationsCopy.deleteTitle, isPresented: $confirmingDelete) {
            Button(DictationsCopy.deleteButton, role: .destructive) { actions.delete(state.id) }
        } message: {
            Text(DictationsCopy.deleteMessage)
        }
    }

    private func fineness(_ text: String) -> some View {
        Button {
            popover.toggle()
        } label: {
            Text(text)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .buttonStyle(.plain)
        // Without hover: Return opens the popover too, as Space does on the focused control (D6).
        .onKeyPress(.return) {
            popover.toggle()
            return .handled
        }
        .accessibilityLabel(text)
        .accessibilityValue(state.finenessAccessibilityValue ?? "")
        .popover(isPresented: $popover, arrowEdge: .bottom) {
            if let lines = state.finenessPopover { DictationFinenessPopover(lines: lines) }
        }
    }

    private func line(_ text: String, status: HealthStatus) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            StatusGlyph(status)
            Text(text)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var controls: some View {
        let id = state.id
        FlowRow(spacing: HaloTokens.Spacing.sm) {
            if let play = state.play {
                Button {
                    if play.isPlaying { actions.pause() } else { actions.play(id) }
                } label: {
                    HStack(spacing: HaloTokens.Spacing.sm) {
                        Image(systemName: play.isPlaying ? "pause.fill" : "play.fill")
                        Text(play.position)
                            .haloTextStyle(HaloTokens.Typography.monoMeta)
                            .monospacedDigit()
                    }
                }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                .accessibilityLabel(play.label)
                .accessibilityValue(play.accessibilityValue)
            }
            if let title = state.transcribe {
                Button(title) { actions.transcribe(id) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .disabled(!state.actionsEnabled)
            }
            if let engines = state.retry, let title = state.retryTitle {
                if engines.count == 1 {
                    Button(title) { actions.retry(id, engines[0].id) }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                        .disabled(!state.actionsEnabled)
                } else {
                    // The same secondary button as its neighbors, opening the engine menu.
                    Menu {
                        ForEach(engines) { engine in
                            Button(engine.name) { actions.retry(id, engine.id) }
                        }
                    } label: {
                        HStack(spacing: HaloTokens.Spacing.xs) {
                            Text(title)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .accessibilityHidden(true)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .menuIndicator(.visible)
                    .fixedSize()
                    .disabled(!state.actionsEnabled)
                }
            }
            if state.copy {
                Button(state.copyTitle) { actions.copy(id) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            }
            if let undo = state.undoAIEdit {
                Button(undo) { actions.toggleAIEdit(id) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            }
            if let restore = state.restorePrevious {
                Button(restore.title) { actions.restorePrevious(id) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .help(restore.help)
                    .accessibilityHint(restore.help)
                    .disabled(!state.actionsEnabled)
            }
            // The plain style has no bezel, so its label would sit one small padding inside the measure's leading
            // edge when it starts a row; pulling it back aligns the word with the title and the text.
            Button(DictationMenuItem.delete.title) { confirmingDelete = true }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
                .padding(.leading, -HaloTokens.Spacing.sm)
                .disabled(!state.actionsEnabled)
        }
    }
}

/// The popover's lines in Martian Mono: "fineness 962" and "No cleanup ran" (DESIGN.md Fineness).
public struct DictationFinenessPopover: View {
    private let lines: [String]

    public init(lines: [String]) {
        self.lines = lines
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .padding(HaloTokens.Spacing.md)
        .accessibilityElement(children: .combine)
    }
}

/// The bar's Writing motion at row size: the ink-3 hourglass with its one gold streak, or the still under Reduce
/// Motion. It announces "Transcribing".
struct TranscribingMark: View {
    var size: CGFloat = 20

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if reduceMotion,
                let image = FloatingBarGlyph.image(for: .writing(labeled: false), dark: colorScheme == .dark)
            {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                HourglassMark(
                    model: FloatingBarModel(kind: .writing(labeled: false), showStreak: true),
                    level: { FloatingBarMotion.stoppedLevelDBFS })
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(DictationsCopy.transcribing)
    }
}

/// Lays controls out in rows that wrap at the column's width, so no control is clipped in a narrow detail.
struct FlowRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, width: width)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let next = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if next > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
