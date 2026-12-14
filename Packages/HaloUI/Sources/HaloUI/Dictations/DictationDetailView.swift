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
    private let reading: ReadingTextView
    private let stack = FlippedStackView()
    private let header = FittingHostingView()
    private let footer = FittingHostingView()
    private var shownText: String?
    private var markers: [DictationReplacementMarker] = []
    private var detailID: String?
    private var state: DictationDetailState?
    private var actions = DictationsActions()
    private var replacementPopover: NSPopover?

    /// Whether the Changes list is open (add-personalization D10). The view holds it, not the hosted footer, so the
    /// footer's height is measured with the list as drawn; a new dictation starts with it closed.
    public var changesExpanded = false {
        didSet {
            guard changesExpanded != oldValue, let state else { return }
            renderFooter(state)
        }
    }

    /// Whether the Correct… sheet is open (D11). Held here like `changesExpanded`, so the whole-window snapshots can
    /// open it.
    public var correcting = false {
        didSet {
            guard correcting != oldValue, let state else { return }
            renderFooter(state)
        }
    }

    /// Whether the Delete confirmation is open. Held here like `correcting`, for the same reason.
    public var confirmingDelete = false {
        didSet {
            guard confirmingDelete != oldValue, let state else { return }
            renderFooter(state)
        }
    }

    init() {
        reading = ReadingTextView(usingTextLayoutManager: true)
        textView = reading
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
        reading.openMarker = { [weak self] ordinal in self?.showReplacement(ordinal: ordinal) }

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
        self.actions = actions
        if state.id != detailID {
            detailID = state.id
            changesExpanded = false
            replacementPopover?.close()
            contentView.scroll(to: NSPoint(x: 0, y: -contentInsets.top))
            reflectScrolledClipView(contentView)
        }
        self.state = state
        header.setRoot(AnyView(DictationDetailHeader(state: state)))
        renderFooter(state)
        if state.opensCorrect {
            // Correct… from a menu: open the sheet once, then tell the model, outside this update.
            if state.correct, state.actionsEnabled { correcting = true }
            let opened = actions.correctOpened
            Task { @MainActor in opened() }
        }
        reading.markers = state.markers
        guard state.shownText != shownText || state.markers != markers else { return }
        if state.shownText != shownText || state.markers.isEmpty { replacementPopover?.close() }
        shownText = state.shownText
        markers = state.markers
        textView.textStorage?.setAttributedString(Self.reading(state.shownText, markers: state.markers))
        textView.isHidden = state.shownText.isEmpty
        textView.invalidateIntrinsicContentSize()
    }

    private func renderFooter(_ state: DictationDetailState) {
        let expanded = Binding<Bool>(
            get: { [weak self] in self?.changesExpanded ?? false },
            set: { [weak self] in self?.changesExpanded = $0 })
        let correcting = Binding<Bool>(
            get: { [weak self] in self?.correcting ?? false },
            set: { [weak self] in self?.correcting = $0 })
        let confirmingDelete = Binding<Bool>(
            get: { [weak self] in self?.confirmingDelete ?? false },
            set: { [weak self] in self?.confirmingDelete = $0 })
        footer.setRoot(
            AnyView(
                DictationDetailFooter(
                    state: state, actions: actions, changesExpanded: expanded, correcting: correcting,
                    confirmingDelete: confirmingDelete)))
    }

    /// Opens the popover of the replacement `ordinal` over its words (D10): what Halo wrote and why, Undo and, for a
    /// name on screen, Add to Dictionary. Clicking a marker opens it; the whole-window snapshots open it directly.
    public func showReplacement(ordinal: Int) {
        guard let state, let marker = state.markers.first(where: { $0.ordinal == ordinal }),
            let rect = reading.rect(of: marker.range)
        else { return }
        replacementPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        let id = state.id
        let actions = actions
        let content = NSHostingController(
            rootView: DictationReplacementPopover(
                marker: marker,
                undo: { [weak popover] in
                    popover?.close()
                    actions.undoReplacement(id, marker.ordinal)
                },
                add: { [weak popover] in
                    popover?.close()
                    actions.addToDictionary(id, marker.term)
                }))
        popover.contentViewController = content
        // The popover's final size before it opens: a popover that shrinks after opening keeps its origin and
        // leaves its arrow away from the words.
        popover.contentSize = content.view.fittingSize
        replacementPopover = popover
        popover.show(relativeTo: rect, of: reading, preferredEdge: .maxY)
    }

    /// SF Pro 15/22 in `ink`: dictated words are the user's words (DESIGN.md), so not New York. Each replacement's
    /// words carry a 1 pt dotted underline in `ink-3` (D10); the letters keep `ink`.
    static func reading(_ text: String, markers: [DictationReplacementMarker] = []) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22
        paragraph.maximumLineHeight = 22
        paragraph.paragraphSpacing = HaloTokens.Layout.paragraphGap
        let result = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 15),
                .foregroundColor: HaloTokens.Color.ink.nsColor,
                .paragraphStyle: paragraph,
            ])
        let length = result.length
        for marker in markers where NSMaxRange(marker.range) <= length {
            result.addAttributes(
                [
                    .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                    .underlineColor: marker.color.nsColor,
                ], range: marker.range)
        }
        return result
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
        // SwiftUI settles some changes (a disclosure opening) after this turn, so measure once more then.
        Task { @MainActor [weak self] in
            self?.measuredWidth = -1
            self?.remeasure()
        }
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

/// A text view laid out by its stack: its height is TextKit 2's usage bounds (estimated past the viewport). A click on
/// a replacement's words opens its popover; VoiceOver reaches each one through the Changes rotor, which reads it as
/// "Siobhan, replaced, Shivon" (add-personalization D10).
private final class ReadingTextView: NSTextView, @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    var markers: [DictationReplacementMarker] = []
    var openMarker: (Int) -> Void = { _ in }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        // The insertion index lies after the clicked letter's midpoint, so the letter before it counts too.
        if event.clickCount == 1,
            let marker = markers.first(where: {
                NSLocationInRange(index, $0.range) || (index > 0 && NSLocationInRange(index - 1, $0.range))
            }), rect(of: marker.range)?.insetBy(dx: -2, dy: -2).contains(point) == true
        {
            openMarker(marker.ordinal)
            return
        }
        super.mouseDown(with: event)
    }

    /// The marked words' first line, in this view's coordinates.
    func rect(of range: NSRange) -> NSRect? {
        guard let window else { return nil }
        let screen = firstRect(forCharacterRange: range, actualRange: nil)
        guard !screen.isEmpty else { return nil }
        return convert(window.convertFromScreen(screen), from: nil)
    }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        guard !markers.isEmpty else { return super.accessibilityCustomRotors() }
        return super.accessibilityCustomRotors() + [
            NSAccessibilityCustomRotor(label: "Changes", itemSearchDelegate: self)
        ]
    }

    func rotor(
        _ rotor: NSAccessibilityCustomRotor, resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
        let current = searchParameters.currentItem?.targetRange.location
        let next: DictationReplacementMarker?
        switch searchParameters.searchDirection {
        case .previous:
            next = markers.last { $0.range.location < (current ?? Int.max) }
        case .next:
            next = markers.first { $0.range.location > (current ?? -1) }
        @unknown default:
            next = nil
        }
        guard let next else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: self)
        result.targetRange = next.range
        result.customLabel = next.accessibilityLabel
        return result
    }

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
    @Binding var changesExpanded: Bool
    @Binding var correcting: Bool
    @Binding var confirmingDelete: Bool

    @State private var popover = false
    @State private var learnedPopover = false

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            if let learned = state.learnedLine { learnedLine(learned) }
            if let title = state.changesTitle { changes(title) }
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
        // Halo's own sheet, not the system dialog: its destructive button measured below 4.5:1 (#119, #177).
        .sheet(isPresented: $confirmingDelete) {
            HaloDestructiveConfirmation(
                title: DictationsCopy.deleteTitle, message: DictationsCopy.deleteMessage,
                confirmTitle: DictationsCopy.deleteButton,
                cancel: { confirmingDelete = false },
                confirm: {
                    actions.delete(state.id)
                    confirmingDelete = false
                })
        }
        .alert(
            state.retryConfirmation ?? "",
            isPresented: Binding(get: { state.retryConfirmation != nil }, set: { _ in })
        ) {
            Button(DictationsCopy.retry) { actions.confirmRetry(true) }
            Button(DictationsCopy.cancel, role: .cancel) { actions.confirmRetry(false) }
        }
        .sheet(isPresented: $correcting) {
            DictationCorrectSheet(
                text: state.shownText,
                save: { text in
                    correcting = false
                    actions.correct(state.id, text)
                },
                cancel: { correcting = false })
        }
    }

    /// What Correct… taught Halo, with Undo (D11). A line naming several spellings opens a popover listing them.
    private func learnedLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            StatusGlyph(.info)
            if state.learnedPairs.isEmpty {
                Text(text)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button {
                    learnedPopover.toggle()
                } label: {
                    Text(text)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                .buttonStyle(.plain)
                .accessibilityValue(state.learnedPairs.joined(separator: " "))
                .popover(isPresented: $learnedPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                        ForEach(state.learnedPairs, id: \.self) { line in
                            Text(line)
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink.color)
                        }
                    }
                    .padding(HaloTokens.Spacing.md)
                }
            }
            Button(DictationsCopy.undo) { actions.undoLearned() }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        }
    }

    /// The Changes list (D10): one row per live replacement with its own Undo (and Add to Dictionary for a name on
    /// screen), reachable with Tab and Full Keyboard Access; Undo All for two or more.
    private func changes(_ title: String) -> some View {
        DisclosureGroup(isExpanded: $changesExpanded) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                ForEach(state.markers) { marker in
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        Text(marker.row)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(marker.accessibilityLabel)
                        Spacer(minLength: HaloTokens.Spacing.sm)
                        if marker.addToDictionary {
                            Button(DictationsCopy.addToDictionary) { actions.addToDictionary(state.id, marker.term) }
                                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                        }
                        Button(DictationsCopy.undo) { actions.undoReplacement(state.id, marker.ordinal) }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                            .accessibilityLabel("\(DictationsCopy.undo), \(marker.accessibilityLabel)")
                    }
                    .accessibilityElement(children: .contain)
                }
                if state.undoAll {
                    Button(DictationsCopy.undoAll) { actions.undoAllReplacements(state.id) }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                }
            }
            .padding(.top, HaloTokens.Spacing.sm)
        } label: {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    /// The actions wrap among themselves; Delete… stays apart at the trailing edge of the first line.
    private var controls: some View {
        HStack(alignment: .top, spacing: HaloTokens.Spacing.sm) {
            actionButtons
            Spacer(minLength: HaloTokens.Spacing.sm)
            Button(DictationMenuItem.delete.title) { confirmingDelete = true }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
                .disabled(!state.actionsEnabled)
        }
    }

    @ViewBuilder private var actionButtons: some View {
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
                Button {
                    actions.copy(id)
                } label: {
                    DictationCopyGlyph(copied: state.copyTitle == DictationsCopy.copied)
                }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                .accessibilityLabel(state.copyTitle)
                .help(DictationsCopy.copy)
            }
            if state.correct {
                // ⌘E is Edit › Correct Dictation…, which opens this sheet too.
                Button(DictationsCopy.correct) { correcting = true }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .help(DictationsCopy.correctHelp)
                    .disabled(!state.actionsEnabled)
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
        }
    }
}

/// A replacement's popover (add-personalization D10): what Halo wrote and where it came from, the clipboard line for
/// a snippet that found none, what Undo does, then Undo and, for a name on screen, Add to Dictionary.
public struct DictationReplacementPopover: View {
    private let marker: DictationReplacementMarker
    private let undo: () -> Void
    private let add: () -> Void

    public init(marker: DictationReplacementMarker, undo: @escaping () -> Void, add: @escaping () -> Void) {
        self.marker = marker
        self.undo = undo
        self.add = add
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text(marker.sentence)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
            if let clipboard = marker.clipboardLine {
                Text(clipboard)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            Text(marker.undoLine)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button(DictationsCopy.undo, action: undo)
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                if marker.addToDictionary {
                    Button(DictationsCopy.addToDictionary, action: add)
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 320, alignment: .leading)
        .padding(HaloTokens.Spacing.lg)
    }
}

/// Correct… (add-personalization D11): the shown text in an editable TextKit 2 text view in the reading style, with
/// Cancel and Save. Save is off while the text is empty or unchanged.
struct DictationCorrectSheet: View {
    let original: String
    let save: (String) -> Void
    let cancel: () -> Void
    @State private var text: String

    init(text: String, save: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        original = text
        self.save = save
        self.cancel = cancel
        _text = State(initialValue: text)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Text(DictationsCopy.correctTitle)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                // The same rounded, ruled field as the snippet editor.
                CorrectionTextView(text: $text)
                    .frame(minHeight: 160, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: HaloTokens.Radius.md))
                    .overlay(
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                            .strokeBorder(HaloTokens.Color.rule.color, lineWidth: 1))
                Text(DictationsCopy.correctCaption)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer()
                Button(DictationsCopy.cancel, action: cancel)
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(DictationsCopy.correctSave) { save(trimmed) }
                    .buttonStyle(HaloButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || trimmed == original)
            }
        }
        .padding(HaloTokens.Layout.contentInset)
        .frame(width: 520)
        .background(HaloTokens.Color.ground.color)
    }
}

/// An editable `NSTextView` on TextKit 2 in its own scroll view, in the reading style (SF Pro 15/22, `ink`).
private struct CorrectionTextView: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = HaloTokens.Color.surface.nsColor
        let view = NSTextView(usingTextLayoutManager: true)
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: HaloTokens.Spacing.sm, height: HaloTokens.Spacing.sm)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.font = NSFont.systemFont(ofSize: 15)
        view.textColor = HaloTokens.Color.ink.nsColor
        view.insertionPointColor = HaloTokens.Color.ink.nsColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22
        paragraph.maximumLineHeight = 22
        view.defaultParagraphStyle = paragraph
        view.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: HaloTokens.Color.ink.nsColor,
            .paragraphStyle: paragraph,
        ]
        view.textStorage?.setAttributedString(DictationDetailScrollView.reading(text))
        view.setAccessibilityLabel(DictationsCopy.textLabel)
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    final class Coordinator: NSObject, NSTextViewDelegate {
        let text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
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
