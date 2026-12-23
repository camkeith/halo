import AppKit
import SwiftUI

/// The Dictations detail column (add-dictation-history D10). One AppKit `NSScrollView` fills the column and is its
/// only scroll view, over the page's `ground`; it runs under the toolbar while `automaticallyAdjustsContentInsets`
/// starts the content below it. Its flipped document stack holds a hosted SwiftUI header, the reading `NSTextView` on
/// TextKit 2 (no scroll view of its own, so only the viewport is laid out, even for megabytes of text) and a hosted
/// footer with the hallmark, fineness, controls, progress and notices. Everything is leading-aligned within the 680 pt
/// measure.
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
    let reading: ReadingTextView
    private let stack = FlippedStackView()
    private let header = FittingHostingView()
    private let footer = FittingHostingView()
    /// The transcript player row between the header and the text (add-transcript-player D11).
    public let playerView = TranscriptPlayerView()
    /// The player's place in the stack. The row itself floats in `playerRow` over it, a subview of the same document,
    /// and sticks under the top of the column once the text scrolls past (no second scroll view, no band).
    private let playerSlot = NSView()
    /// The sticky row: the player on the column's own ground, half the stack spacing above and below.
    let playerRow = StickyPlayerRow()
    /// Jump to Playing: shown while playing with following off (D12).
    let jumpButton = NSButton(title: "Jump to Playing", target: nil, action: nil)
    /// Whether the text follows playback; a user scroll while playing turns it off (D12).
    public private(set) var following = true
    private var shownSeeks = 0
    /// Where a running follow scroll is going, so the next frames neither restart it nor measure a half-way view.
    private var followTarget: NSPoint?
    /// Follow scrolls started, for tests.
    private(set) var followScrolls = 0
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

    init() {
        reading = ReadingTextView(usingTextLayoutManager: true)
        textView = reading
        super.init(frame: .zero)
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        // The page draws `ground` behind it: AppKit tints the toolbar region after a scroll view that draws its own
        // background, which came out white on macOS 27.0.
        drawsBackground = false
        automaticallyAdjustsContentInsets = true
        borderType = .noBorder

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        // From the start: AppKit makes the layer only when the view first draws, too late for the current word's fill
        // of a detail opened paused, which gets one position and no further frame.
        textView.wantsLayer = true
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
        for view in [header, playerSlot, textView, footer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(view)
        }
        playerSlot.isHidden = true
        playerRow.isHidden = true
        playerRow.addSubview(playerView)
        stack.addSubview(playerRow)
        reading.scrolledByKey = { [weak self] in self?.userScrolled() }
        // A gesture or a scroller drag announces itself before it moves; a wheel mouse only as it does.
        for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(liveScroll(_:)), name: name, object: self)
        }
        stack.onLayout = { [weak self] in self?.placePlayerRow() }
        stack.accessibilityOrder = { [weak self] in
            guard let self else { return [] }
            return [self.header, self.playerRow, self.textView, self.footer]
        }
        documentView = stack
        playerView.onFrame = { [weak self] position in self?.follow(position) }
        reading.wordAction = { [weak self] location, play in self?.wordClicked(location, play: play) }
        jumpButton.bezelStyle = .glass
        jumpButton.image = NSImage(systemSymbolName: PlayerSymbols.jumpToPlaying, accessibilityDescription: nil)
        jumpButton.imagePosition = .imageLeading
        jumpButton.toolTip = "Scroll back to the words being played."
        jumpButton.target = self
        jumpButton.action = #selector(jumpToPlaying(_:))
        jumpButton.isHidden = true
        addSubview(jumpButton)

        var constraints = [
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
        ]
        constraints.append(playerSlot.heightAnchor.constraint(equalToConstant: TranscriptPlayerView.height))
        for view in [header, playerSlot, textView, footer] as [NSView] {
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
            following = true
            followTarget = nil
            reading.resetHighlight()
            changesExpanded = false
            replacementPopover?.close()
            contentView.scroll(to: NSPoint(x: 0, y: -contentInsets.top))
            reflectScrolledClipView(contentView)
        }
        self.state = state
        reading.remember = actions.remember.map { remember in { words in remember(state.id, words) } }
        header.setRoot(AnyView(DictationDetailHeader(state: state)))
        renderFooter(state)
        if state.opensCorrect {
            // Correct… from a menu: open the sheet once, then tell the model, outside this update.
            if state.correct, state.actionsEnabled { correcting = true }
            let opened = actions.correctOpened
            Task { @MainActor in opened() }
        }
        reading.markers = state.markers
        updatePlayer(state.player, actions: actions)
        guard state.shownText != shownText || state.markers != markers else { return }
        if state.shownText != shownText || state.markers.isEmpty { replacementPopover?.close() }
        shownText = state.shownText
        markers = state.markers
        textView.textStorage?.setAttributedString(Self.reading(state.shownText, markers: state.markers))
        textView.isHidden = state.shownText.isEmpty
        textView.invalidateIntrinsicContentSize()
        reading.resetHighlight()
        playerView.refreshPosition()
    }

    // MARK: Player (add-transcript-player D11 to D13)

    private func updatePlayer(_ player: TranscriptPlayerState?, actions: DictationsActions) {
        guard let player else {
            playerSlot.isHidden = true
            playerRow.isHidden = true
            reading.timed = false
            reading.isPlaying = false
            reading.togglePlay = nil
            reading.resetHighlight()
            jumpButton.isHidden = true
            playerView.clear()
            return
        }
        if playerSlot.isHidden {
            playerSlot.isHidden = false
            playerRow.isHidden = false
            stack.layoutSubtreeIfNeeded()
            placePlayerRow()
        }
        playerView.source = actions.playbackSource()
        playerView.actions = actions.player
        reading.togglePlay = { [weak self] in self?.playerView.togglePlay() }
        reading.timed = player.timed
        reading.isPlaying = player.isPlaying
        reading.engaged = player.isEngaged
        if !player.isPlaying || player.seeks != shownSeeks { following = true }
        shownSeeks = player.seeks
        playerView.update(state: player)
        jumpButton.isHidden = !(player.isPlaying && !following)
    }

    /// The top of the visible document, under the toolbar.
    private var visibleTop: CGFloat { contentView.bounds.minY + contentInsets.top }

    /// Places the sticky row over its slot, or at the top of the visible document once the slot scrolled above it,
    /// never past the end of the document.
    func placePlayerRow() {
        guard !playerSlot.isHidden else { return }
        let pad = StickyPlayerRow.padding
        let slot = playerSlot.frame
        let height = slot.height + 2 * pad
        let lowest = max(slot.minY - pad, stack.bounds.height - height)
        let y = min(max(slot.minY - pad, visibleTop), lowest)
        let frame = NSRect(x: slot.minX, y: y, width: slot.width, height: height)
        guard playerRow.frame != frame else { return }
        playerRow.frame = frame
        playerView.frame = NSRect(x: 0, y: pad, width: slot.width, height: slot.height)
        playerRow.isStuck = y > slot.minY - pad
    }

    /// `NSScrollView` lays out its own subviews here and applies no constraints to an added one, so Jump to Playing is
    /// placed by hand: centered on the column (inside the insets of the floating sidebar), `lg` above the bottom.
    public override func tile() {
        super.tile()
        let size = jumpButton.fittingSize
        let left = bounds.minX + contentInsets.left
        let center = left + (bounds.maxX - contentInsets.right - left) / 2
        let y = isFlipped ? bounds.maxY - HaloTokens.Spacing.lg - size.height : bounds.minY + HaloTokens.Spacing.lg
        jumpButton.frame = NSRect(
            x: (center - size.width / 2).rounded(), y: y, width: size.width, height: size.height)
    }

    public override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        placePlayerRow()
    }

    /// Each frame's position: the reading text's played prefix and current word, then following (D12).
    func follow(_ position: Double) {
        guard let player = state?.player else { return }
        let highlight = player.isEngaged && player.timed ? playerView.source?.readingHighlight(at: position) : nil
        reading.apply(highlight, rate: player.rate)
        guard player.isPlaying, following, highlight?.current != nil, let rect = reading.currentRect else { return }
        let inDocument = reading.convert(rect, to: stack)
        // While a follow scroll runs, the view counts as where it is going.
        let visible = NSRect(origin: followTarget ?? contentView.bounds.origin, size: contentView.bounds.size)
        // The sticky row covers the top of the column while the text scrolls under it.
        let covered = playerRow.isHidden ? 0 : playerRow.frame.height
        let top = visible.minY + contentInsets.top + covered + 24
        let bottom = visible.maxY - 64
        guard inDocument.minY < top || inDocument.maxY > bottom else { return }
        let textHeight = visible.height - contentInsets.top - covered
        let target = max(-contentInsets.top, inDocument.minY - contentInsets.top - covered - textHeight / 3)
        let maxY = max(stack.frame.height - visible.height, -contentInsets.top)
        let origin = NSPoint(x: visible.minX, y: min(target, maxY))
        // At the end of the document the line stays low; there is nowhere left to scroll.
        guard abs(origin.y - visible.minY) > 0.5 else { return }
        followScrolls += 1
        if PlayerMotion.reduceMotion {
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
        } else {
            followTarget = origin
            NSAnimationContext.runAnimationGroup { context in
                context.duration = HaloTokens.Motion.snap
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                contentView.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    if self?.followTarget == origin { self?.followTarget = nil }
                }
            }
            reflectScrolledClipView(contentView)
        }
    }

    @objc private func liveScroll(_ notification: Notification) { userScrolled() }

    /// A user scroll (wheel, trackpad, scroller, page keys) while playing turns following off and shows Jump to
    /// Playing (D12). A follow scroll still running stops where it is.
    func userScrolled() {
        guard state?.player?.isPlaying == true, following else { return }
        following = false
        jumpButton.isHidden = false
        guard followTarget != nil else { return }
        followTarget = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            contentView.animator().setBoundsOrigin(contentView.bounds.origin)
        }
    }

    /// Page Up, Page Down, Home and End reach the scroll view when a control has the focus.
    public override func keyDown(with event: NSEvent) {
        if [116, 121, 115, 119].contains(event.keyCode) { userScrolled() }
        super.keyDown(with: event)
    }

    /// Jump to Playing (the button, and Controls › Jump to Playing through the responder chain).
    @objc public func jumpToPlaying(_ sender: Any?) {
        following = true
        jumpButton.isHidden = true
        playerView.refreshPosition()
    }

    private func wordClicked(_ location: Int, play: Bool) {
        following = true
        jumpButton.isHidden = true
        actions.player.playFromText(location, play)
    }

    private func renderFooter(_ state: DictationDetailState) {
        let expanded = Binding<Bool>(
            get: { [weak self] in self?.changesExpanded ?? false },
            set: { [weak self] in self?.changesExpanded = $0 })
        let correcting = Binding<Bool>(
            get: { [weak self] in self?.correcting ?? false },
            set: { [weak self] in self?.correcting = $0 })
        footer.setRoot(
            AnyView(
                DictationDetailFooter(
                    state: state, actions: actions, changesExpanded: expanded, correcting: correcting)))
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
    /// words carry a 1 pt dotted underline in `ink-3` (D10); the letters keep `ink`. A meeting's line passes its own
    /// size, with no gap between paragraphs, its speaker's color, and line breaks where SwiftUI's `Text` has them
    /// (add-meeting-replay D1).
    static func reading(
        _ text: String, markers: [DictationReplacementMarker] = [], size: CGFloat = 15, lineHeight: CGFloat = 22,
        lineSpacing: CGFloat = 0, paragraphGap: CGFloat = HaloTokens.Layout.paragraphGap,
        color: ColorToken = HaloTokens.Color.ink, breaksAsText: Bool = false
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        if breaksAsText {
            paragraph.lineBreakStrategy = .standard
            paragraph.alignment = .left
        }
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineSpacing = lineSpacing
        paragraph.paragraphSpacing = paragraphGap
        let result = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: size),
                .foregroundColor: color.nsColor,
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

/// The transcript player row that sticks under the top of the Dictations detail (add-transcript-player D11): the
/// column's own ground behind the player, so text scrolling under it is hidden without a band, stroke or shadow.
final class StickyPlayerRow: NSView {
    /// Half the stack's spacing above and below the player.
    static let padding = HaloTokens.Spacing.xl2 / 2
    /// True while the row is held at the top of the column instead of its place in the text.
    var isStuck = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    /// The ground token resolves per appearance, so it is set again when the appearance changes.
    override func updateLayer() {
        layer?.backgroundColor = HaloTokens.Color.ground.nsColor.cgColor
    }

}

/// The stack scrolls from the top.
private final class FlippedStackView: NSStackView {
    /// Runs after each layout, so the sticky player row follows its slot.
    var onLayout: (() -> Void)?
    /// The reading order for VoiceOver: the floating player row in its slot's place, not after the footer.
    var accessibilityOrder: (() -> [NSView])?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func accessibilityChildren() -> [Any]? {
        guard let order = accessibilityOrder?() else { return super.accessibilityChildren() }
        return NSAccessibility.unignoredChildren(from: order.filter { !$0.isHidden })
    }

    override var isFlipped: Bool { true }
}

/// How the current-word fill moves to the next word (add-transcript-player D12): it glides between neighbors on one
/// line fragment for min(140 ms, half the word's on-screen time at the rate), and jumps when that is under 50 ms,
/// when the next word is on another line fragment, from nothing, and under Reduce Motion.
enum GlidePlanner {
    /// The glide in seconds, or nil for a jump.
    static func glide(from previous: CGRect?, to next: CGRect, milliseconds: Int, rate: Double, reduceMotion: Bool)
        -> Double?
    {
        guard let previous, abs(previous.midY - next.midY) < 1, !reduceMotion else { return nil }
        let onScreen = Double(milliseconds) / 1000 / max(rate, 0.1)
        let glide = min(0.14, onScreen / 2)
        return glide < 0.05 ? nil : glide
    }
}

/// A text view laid out by its stack: its height is TextKit 2's usage bounds (estimated past the viewport). A click on
/// a replacement's words opens its popover; VoiceOver reaches each one through the Changes rotor, which reads it as
/// "kubectl, replaced, cube cuttle" (add-personalization D10).
final class ReadingTextView: NSTextView, @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    var markers: [DictationReplacementMarker] = []
    var openMarker: (Int) -> Void = { _ in }
    /// The transcript has a usable word timeline: a click on a word seeks (add-transcript-player D12).
    var timed = false
    var isPlaying = false
    var engaged = false
    var togglePlay: (() -> Void)?
    /// A word click at a UTF-16 location: seek and play (true), or move only the playhead (false).
    var wordAction: (Int, Bool) -> Void = { _, _ in }
    /// Takes the selected words to Memory; nil hides Remember….
    var remember: ((String) -> Void)?
    private var pendingWord: DispatchWorkItem?
    /// Runs a deferred single click after the double-click interval; tests run it by hand.
    var schedule: (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    /// A key scrolled the page (Page Up and Down, Home, End), so the detail stops following playback.
    var scrolledByKey: () -> Void = {}
    /// The ink of words already spoken where the text itself rests in another ink (a meeting's Others lines are
    /// `ink-2`); nil shows the text's own color (add-meeting-replay D4).
    var playedColor: NSColor?
    /// Items the owner adds under the text's own menu, made new each time it opens (a menu item fits one menu).
    var extraItems: () -> [NSMenuItem] = { [] }
    /// The text is one line of a page that holds a view for each: out of the Tab order (a click still selects in it),
    /// its selection goes when another line takes the focus, and its height is the page's business.
    var isLine = false
    /// The view had the keyboard focus and left the page with its row.
    var leftWithFocus: () -> Void = {}
    /// The end of the played prefix the rendering attributes describe; -1 when the text is plain.
    private(set) var appliedBound = -1
    private(set) var currentRange: NSRange?
    /// The current word's frame, measured when the word or the layout changes and not per frame.
    private(set) var currentRect: NSRect?
    let currentFill = CALayer()
    let contrastUnderline = CALayer()
    /// Beside a page's spoken lines under Increase Contrast, where ink against `ink-2` is the only other sign.
    let spokenMark = CALayer()

    // MARK: Following playback (add-transcript-player D12)

    /// Plain ink, no current word: at rest and on a new text.
    func resetHighlight() {
        if appliedBound != -1, let manager = textLayoutManager {
            manager.removeRenderingAttribute(.foregroundColor, for: manager.documentRange)
        }
        appliedBound = -1
        currentRange = nil
        currentRect = nil
        currentFill.isHidden = true
        contrastUnderline.isHidden = true
        spokenMark.isHidden = true
    }

    /// Played words (through the current one) in ink, the rest in ink-2, through TextKit 2 rendering attributes on the
    /// changed range only, never the text storage; the current word on a soft `sunken` fill (never gold, no outline).
    /// `fades` is false for a line that only now scrolls into view.
    func apply(_ highlight: ReadingHighlight?, rate: Double, fades: Bool = true) {
        guard let highlight, let manager = textLayoutManager else {
            if appliedBound != -1, fades { fadeAll() }
            resetHighlight()
            return
        }
        let length = (string as NSString).length
        let bound = min(max(highlight.playedUpperBound, 0), length)
        let unplayed = HaloTokens.Color.ink2.nsColor
        if appliedBound == -1 {
            if let range = textRange(NSRange(location: bound, length: length - bound)) {
                manager.setRenderingAttributes([.foregroundColor: unplayed], for: range)
            }
            if playedColor != nil { showPlayed(NSRange(location: 0, length: bound), in: manager) }
            if fades { fadeAll() }
        } else if bound > appliedBound {
            showPlayed(NSRange(location: appliedBound, length: bound - appliedBound), in: manager)
        } else if bound < appliedBound, let range = textRange(NSRange(location: bound, length: appliedBound - bound)) {
            manager.setRenderingAttributes([.foregroundColor: unplayed], for: range)
        }
        appliedBound = bound
        placeSpokenMark()
        // A timeline aligned to the text before an edit can point past the end until the new one arrives.
        let current = highlight.current.flatMap { NSMaxRange($0) <= length ? $0 : nil }
        moveFill(to: current, milliseconds: highlight.currentMilliseconds, rate: rate)
    }

    private func placeSpokenMark() {
        guard isLine, let layer else { return }
        if spokenMark.superlayer == nil {
            layer.addSublayer(spokenMark)
            applyFillColors()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // In the space before the text, as high as its letters.
        spokenMark.frame = CGRect(x: -HaloTokens.Spacing.sm, y: 0, width: 2, height: max(bounds.height - 3, 0))
        spokenMark.isHidden = appliedBound <= 0 || !PlayerMotion.increaseContrast
        CATransaction.commit()
    }

    private func showPlayed(_ range: NSRange, in manager: NSTextLayoutManager) {
        guard range.length > 0, let range = textRange(range) else { return }
        if let playedColor {
            manager.setRenderingAttributes([.foregroundColor: playedColor], for: range)
        } else {
            manager.removeRenderingAttribute(.foregroundColor, for: range)
        }
    }

    /// The engage and end-of-playback change explained with motion: a short crossfade of the whole text over `quick`
    /// (instant under Reduce Motion). Per-word steps stay instant.
    private func fadeAll() {
        guard !PlayerMotion.reduceMotion, let layer else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = HaloTokens.Motion.quick
        layer.add(fade, forKey: "engage")
    }

    /// The current word's fill glides between neighbors on a line for min(140 ms, half its on-screen time), jumps
    /// under 50 ms, across line fragments and under Reduce Motion, and hides in a pause.
    private func moveFill(to range: NSRange?, milliseconds: Int, rate: Double) {
        if currentFill.superlayer == nil, let layer {
            layer.insertSublayer(currentFill, at: 0)
            layer.addSublayer(contrastUnderline)
            currentFill.cornerRadius = 4
        }
        // The same word as the last frame: nothing to measure.
        if let range, range == currentRange { return }
        guard let range, let rect = rect(ofTextRange: range) else {
            currentRange = nil
            currentRect = nil
            currentFill.isHidden = true
            contrastUnderline.isHidden = true
            return
        }
        let frame = rect.insetBy(dx: -2, dy: 0)
        let glide = GlidePlanner.glide(
            from: currentFill.isHidden ? nil : currentFill.frame, to: frame, milliseconds: milliseconds, rate: rate,
            reduceMotion: PlayerMotion.reduceMotion)
        currentRange = range
        currentRect = rect
        applyFillColors()
        CATransaction.begin()
        CATransaction.setDisableActions(glide == nil)
        if let glide {
            CATransaction.setAnimationDuration(glide)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        }
        currentFill.frame = frame
        currentFill.isHidden = false
        contrastUnderline.frame = CGRect(x: rect.minX, y: rect.maxY - 1.5, width: rect.width, height: 1.5)
        contrastUnderline.isHidden = !PlayerMotion.increaseContrast
        CATransaction.commit()
    }

    private func applyFillColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            currentFill.backgroundColor = HaloTokens.Color.sunken.nsColor.cgColor
            contrastUnderline.backgroundColor = HaloTokens.Color.ink.nsColor.cgColor
            spokenMark.backgroundColor = HaloTokens.Color.ink.nsColor.cgColor
        }
    }

    /// Layer colors do not follow the appearance, and while paused no next word would set them again.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyFillColors()
        CATransaction.commit()
    }

    func textRange(_ range: NSRange) -> NSTextRange? {
        guard let content = textLayoutManager?.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// The first line fragment's frame of `range`, in this view's coordinates.
    func rect(ofTextRange range: NSRange) -> NSRect? {
        guard let manager = textLayoutManager, let textRange = textRange(range) else { return nil }
        manager.ensureLayout(for: textRange)
        var found: CGRect?
        manager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            found = frame
            return false
        }
        guard let found else { return nil }
        return found.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
            let togglePlay
        {
            togglePlay()
            return
        }
        super.keyDown(with: event)
    }

    override var canBecomeKeyView: Bool { !isLine && super.canBecomeKeyView }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if isLine { setSelectedRange(NSRange(location: 0, length: 0)) }
        // SwiftUI hides a row that scrolled away before it drops it, and AppKit then takes the focus.
        if window == nil || isHiddenOrHasHiddenAncestor { leftWithFocus() }
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let window, window.firstResponder === self { leftWithFocus() }
        super.viewWillMove(toWindow: newWindow)
    }

    private static let scrollCommands: Set<Selector> = [
        #selector(scrollPageUp(_:)), #selector(scrollPageDown(_:)), #selector(pageUp(_:)), #selector(pageDown(_:)),
        #selector(pageUpAndModifySelection(_:)), #selector(pageDownAndModifySelection(_:)),
        #selector(scrollToBeginningOfDocument(_:)), #selector(scrollToEndOfDocument(_:)),
        #selector(scrollLineUp(_:)), #selector(scrollLineDown(_:)),
        #selector(moveToBeginningOfDocument(_:)), #selector(moveToEndOfDocument(_:)),
    ]

    override func doCommand(by selector: Selector) {
        if Self.scrollCommands.contains(selector) { scrolledByKey() }
        super.doCommand(by: selector)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let extra = extraItems()
        if !extra.isEmpty {
            menu.addItem(.separator())
            extra.forEach(menu.addItem)
        }
        if remember != nil, selectedRange().length > 0 {
            let item = NSMenuItem(title: "Remember…", action: #selector(rememberSelection(_:)), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
        }
        guard timed else { return menu }
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let item = NSMenuItem(title: "Play from Here", action: #selector(playFromHere(_:)), keyEquivalent: "")
        item.target = self
        item.tag = index
        item.image = NSImage(systemSymbolName: PlayerSymbols.play, accessibilityDescription: nil)
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    /// A second click (or any mouse-down) drops a single click still waiting for the double-click interval.
    func cancelPendingClick() {
        pendingWord?.cancel()
        pendingWord = nil
    }

    @objc func rememberSelection(_ sender: Any?) {
        remember?((string as NSString).substring(with: selectedRange()))
    }

    @objc private func playFromHere(_ sender: NSMenuItem) {
        wordAction(sender.tag, true)
    }

    override func mouseDown(with event: NSEvent) {
        cancelPendingClick()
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
        let plain = event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty
        // The selection loop runs until the mouse is up; a drag selects as usual and seeks nowhere.
        super.mouseDown(with: event)
        clicked(at: index, clickCount: event.clickCount, plain: plain)
    }

    /// After the selection loop: what a click at `index` does (D12). While playing a plain click seeks and keeps
    /// playing. While idle or paused it is not a request to play: it waits out a double-click, then moves only the
    /// playhead; a double-click selects the word and cancels that, so the text stays plain and the playhead stays.
    func clicked(at index: Int, clickCount: Int, plain: Bool) {
        guard timed, clickCount == 1, plain, selectedRange().length == 0 else { return }
        if isPlaying {
            wordAction(index, true)
            return
        }
        let action = wordAction
        let work = DispatchWorkItem { action(index, false) }
        pendingWord = work
        schedule(NSEvent.doubleClickInterval, work)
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
        guard !isLine else { return }
        if widthChanged || newSize.height != intrinsicContentSize.height { invalidateIntrinsicContentSize() }
    }

    override func layout() {
        super.layout()
        if !isLine, abs(frame.height - intrinsicContentSize.height) > 0.5 { invalidateIntrinsicContentSize() }
        placeFillAfterReflow()
        if appliedBound > 0 { placeSpokenMark() }
    }

    /// A reflow (a window resize, the sidebar) moves the current word, so its fill and underline move with it at once.
    private func placeFillAfterReflow() {
        guard let currentRange, !currentFill.isHidden, let rect = rect(ofTextRange: currentRange) else { return }
        currentRect = rect
        let frame = rect.insetBy(dx: -2, dy: 0)
        guard frame != currentFill.frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        currentFill.frame = frame
        contrastUnderline.frame = CGRect(x: rect.minX, y: rect.maxY - 1.5, width: rect.width, height: 1.5)
        CATransaction.commit()
    }
}

// MARK: - Header and footer

private struct DictationDetailHeader: View {
    let state: DictationDetailState

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            // Halo's own title stands over the words; the day then joins the meta line (add-notes-ai D17).
            Text(state.heading)
                .haloTextStyle(HaloTokens.Typography.titleMeeting)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                Text(state.time)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                if !state.headingMeta.isEmpty {
                    Text("\u{00B7} \(state.headingMeta)")
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
            .accessibilityElement(children: .combine)
            if let note = state.writtenTitleNote {
                Text(note)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
            }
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

    @State private var popover = false
    @State private var learnedPopover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .disclosureGroupStyle(HaloDisclosureStyle(ink: HaloTokens.Color.ink2, reduceMotion: reduceMotion))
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

    /// The actions wrap among themselves; Move to Trash stays apart at the trailing edge of the first line. It never
    /// asks: the window's notice and Edit › Undo put it back (add-trash-everywhere D9).
    private var controls: some View {
        HStack(alignment: .top, spacing: HaloTokens.Spacing.sm) {
            actionButtons
            Spacer(minLength: HaloTokens.Spacing.sm)
            Button(DictationMenuItem.delete.title) { actions.delete(state.id) }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
                .disabled(!state.actionsEnabled)
        }
    }

    @ViewBuilder private var actionButtons: some View {
        let id = state.id
        FlowRow(spacing: HaloTokens.Spacing.sm) {
            if let play = state.play, state.player == nil {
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
struct CorrectionTextView: NSViewRepresentable {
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
