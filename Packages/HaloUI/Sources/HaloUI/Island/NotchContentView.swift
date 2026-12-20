import AppKit
import SwiftUI

/// Everything the island draws inside its shape, as one value (improve-notch-island D10 to D16, report 17 §3).
/// The App builds it; `NotchContentView` only renders it. Coordinates come from `NotchMetrics` and
/// `NotchLayout`, the same inputs the hull uses, so the content sits where the shape is.
public struct NotchContentState: Sendable, Equatable {
    /// The leading wing.
    public enum Leading: Sendable, Equatable {
        /// A dictation: the bar's live mark over the island's ghost (D11).
        case live(FloatingBarModel)
        /// The ink-3 still mark: the idle mark of an open dial, or a notice's mark with its role badge.
        case still(badge: HaloNotice.Role?)
    }

    /// A meeting's dot in the leading wing (add-notch-meetings D1). Recording and paused differ by shape, not only by
    /// color: the solid dot, gold while recording; while paused an ink-3 dot beside the mark, or `pause.fill` alone.
    public enum MeetingDot: Sendable, Equatable {
        case recording
        case paused
    }

    /// The one reading in the right wing.
    public enum Trailing: Sendable, Equatable {
        /// A timer or the latency figure, Martian Mono 11.
        case text(String)
        /// A 16 pt glyph.
        case symbol(String)
    }

    /// The dial's meta row when no control is hovered or focused.
    public enum Meta: Sendable, Equatable {
        case text(String)
        /// Once ever, the first time the dial opens (D8).
        case presentingHint(chord: String)
        /// For 4 s after Undo AI Edit or Redo AI Edit (D13).
        case aiEdit(undone: Bool)

        public var text: String {
            switch self {
            case .text(let text): text
            case .presentingHint(let chord): "Presenting? \(chord) hides Halo"
            case .aiEdit(let undone): DialCatalog.aiEditConfirmation(undone: undone)
            }
        }
    }

    public struct Hallmark: Sendable, Equatable {
        /// "on this Mac · Parakeet Ultra · 0.38 s".
        public var text: String
        /// The same line with the cleanup model, for the help tag and VoiceOver.
        public var help: String

        public init(text: String, help: String) {
            self.text = text
            self.help = help
        }
    }

    public struct Dial: Sendable, Equatable {
        /// Eight entries from `DialCatalog.slots(for:)`.
        public var slots: [DialSlot?]
        public var meta: Meta
        /// The last dictation's full words (S10), or nil for the short layouts (S11, S12).
        public var text: String?
        public var hallmark: Hallmark?
        /// The hub's rows (S13), empty while the hub is closed.
        public var shelf: [NotchShelf.Item]
        /// The one item in the band right of the housing (D12).
        public var statusFigure: StatusFigure?
        public var transcriptSession: UUID?

        public init(
            slots: [DialSlot?], meta: Meta, text: String? = nil, hallmark: Hallmark? = nil,
            shelf: [NotchShelf.Item] = [], statusFigure: StatusFigure? = nil, transcriptSession: UUID? = nil
        ) {
            self.slots = slots
            self.meta = meta
            self.text = text
            self.hallmark = hallmark
            self.shelf = shelf
            self.statusFigure = statusFigure
            self.transcriptSession = transcriptSession
        }
    }

    public enum Body: Sendable, Equatable {
        case none
        case notice(HaloNotice)
        case dial(Dial)
    }

    public var metrics: NotchMetrics
    /// The shape this content belongs to; the body column is its width.
    public var shape: NotchShapeState
    public var leading: Leading?
    /// A meeting is open: its dot outside the leading mark, or alone in the settled 24 pt wing (D1).
    public var meetingDot: MeetingDot?
    /// Monotonic start of the waist draw-on, present only while capture is warming.
    public var warmingSince: TimeInterval?
    public var trailing: Trailing?
    /// Keep only the compact Ready wings mounted during the animated landing.
    public var fadesReadyWings = false
    /// Compact capture under the pointer: the reading lifts from ink-2 to ink (D10).
    public var trailingLifted: Bool
    public var body: Body
    /// The queue presentation that owns the notice action, not just the notice's copy.
    public var noticePresentationID: UUID?
    /// From the panel's tracking area, never a SwiftUI hover handler (D10).
    public var hoveredControl: DialControlID?
    public var hoveredRow: String?
    /// The pinned dial's keyboard focus (D17).
    public var focus: PinnedFocus.Position?
    public var increaseContrast: Bool
    /// Reduce Motion (report 17 §6.2): shapes cross-fade, content fades over 120 ms with no rise or groups, the
    /// latency reading lands at once. Carried in the state so snapshots render the reduced forms.
    public var reduceMotion: Bool
    /// The hull's 1 pt lower edge: Aware on a black band or under Increase Contrast, and the compact hover
    /// acknowledgement under Reduce Motion (D10). `border`, or `border-hc` under Increase Contrast.
    public var lowerEdge: Bool
    /// Only the notch membrane is drawn (add-notch-membrane M11, M13): under Increase Contrast the lower edge's opacity
    /// follows the drawn swell, and the panel is no accessibility element and exposes no children or tooltips.
    public var membraneOnly = false
    /// False while the body leaves (`contentOut`); true brings it in, in two groups.
    public var contentShown: Bool
    /// Live bodies mount transparent. Held fixtures show the settled body immediately.
    public var animatesBodyEntrance = false
    /// The panel's "Halo" group's value: the state and destination ("Listening, into Slack"), or the notice's
    /// title (report 17 §6.1). The App's hosting view is that group; SwiftUI exposes no value on a container.
    public var accessibilityValue: String
    /// The notice badge's glyph size (report 17 §5.1: 9 or 11 pt); the snapshots render both.
    public var badgeSide: CGFloat = HaloTokens.Island.badge

    public init(
        metrics: NotchMetrics, shape: NotchShapeState, leading: Leading? = nil, trailing: Trailing? = nil,
        trailingLifted: Bool = false, body: Body = .none, hoveredControl: DialControlID? = nil,
        hoveredRow: String? = nil, focus: PinnedFocus.Position? = nil, increaseContrast: Bool = false,
        reduceMotion: Bool = false, lowerEdge: Bool = false, contentShown: Bool = true,
        accessibilityValue: String = ""
    ) {
        self.metrics = metrics
        self.shape = shape
        self.leading = leading
        self.trailing = trailing
        self.trailingLifted = trailingLifted
        self.body = body
        self.hoveredControl = hoveredControl
        self.hoveredRow = hoveredRow
        self.focus = focus
        self.increaseContrast = increaseContrast
        self.reduceMotion = reduceMotion
        self.lowerEdge = lowerEdge
        self.contentShown = contentShown
        self.accessibilityValue = accessibilityValue
    }

    /// The panel the content fills (D5).
    public var panelSize: CGSize { IslandPanelSpec.panelSize(metrics: metrics) }

    /// The rendered status figure button in shape coordinates (x from the axis, y down from the top).
    public var statusFigureButtonFrame: CGRect? {
        guard contentShown, case .dial(let dial) = body, let figure = dial.statusFigure else { return nil }
        let size: CGSize
        if let text = figure.figure {
            let type = HaloTokens.Typography.monoMeta
            let font = HaloFonts.ctFont(for: type) as NSFont
            let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
            size = CGSize(width: width, height: type.lineHeight)
        } else {
            size = CGSize(width: 16, height: 16)
        }
        return CGRect(x: trailingWingX, y: (metrics.h - size.height) / 2, width: size.width, height: size.height)
    }

    var trailingWingX: CGFloat { metrics.n / 2 + Self.wingGap }

    /// The meeting dot's frame in shape coordinates (x from the axis, y down from the top), nil without a dot. Beside a
    /// mark it sits outside it, `meetingDotGap` from the ribbon; alone it is centred in the settled wing (D1).
    public var meetingDotFrame: CGRect? {
        guard let meetingDot else { return nil }
        let side = leading == nil && meetingDot == .paused ? Self.meetingPauseSide : MeetingBarState.dotSize
        let centerX: CGFloat =
            if leading != nil {
                -(metrics.n / 2 + Self.wingGap + Self.ribbonWidth + Self.meetingDotGap + side / 2)
            } else {
                -(metrics.n / 2 + (HaloTokens.Island.overdraw + HaloTokens.Island.wingBadge) / 2)
            }
        return CGRect(x: centerX - side / 2, y: (metrics.h - side) / 2, width: side, height: side)
    }

    /// Wing reach needed before the common opacity goes to zero. Use the same type and gap as the view.
    public var readyWingClearance: CGFloat {
        let readingWidth: CGFloat
        if case .text(let text) = trailing {
            let font = HaloFonts.ctFont(for: HaloTokens.Typography.monoMeta) as NSFont
            readingWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        } else {
            readingWidth = trailing == nil ? 0 : 16
        }
        return Self.wingGap + max(18, readingWidth)
    }

    /// The body column's leading x in panel coordinates and its width (the shape's wall-to-wall less two 12 pt
    /// insets): 296 for the dial, more for a wide notice.
    public var column: (x: CGFloat, width: CGFloat) {
        let w = NotchLayout.target(shape, metrics: metrics).w
        return (panelSize.width / 2 - w + Self.inset, 2 * w - 2 * Self.inset)
    }

    /// The notice body's slots: the action in slot 7 and Close in slot 8 (D12).
    public var noticeSlots: [DialSlot?] {
        guard case .notice(let notice) = body else { return [] }
        return DialCatalog.slots(for: DialInputs(layout: .notice(notice)), noticePresentationID: noticePresentationID)
    }

    /// Slot geometry relative to the controls row. Notice buttons follow the trailing edge of the measured column.
    public func controlSlotFrame(_ index: Int) -> (x: CGFloat, width: CGFloat) {
        let frame = DialCatalog.slotFrame(index)
        if case .notice = body {
            return (frame.x + column.width - NotchLayout.contentWidth, frame.width)
        }
        return frame
    }

    /// A hovered control takes precedence. Keyboard focus alone does not replace the one-time presenting hint.
    public var captionSlot: DialSlot? {
        guard case .dial(let dial) = body else { return nil }
        if let hoveredControl, let slot = dial.slots.compactMap({ $0 }).first(where: { $0.id == hoveredControl }) {
            return slot
        }
        if case .presentingHint = dial.meta { return nil }
        if case .slot(let index) = focus, dial.slots.indices.contains(index) { return dial.slots[index] }
        return nil
    }

    static let inset: CGFloat = 12
    /// The controls row's top: T + 8 in every layout (report 17 §3.3).
    public static let rowTop: CGFloat = 8
    /// Gaps from the controls row's top: meta at 36, text at 54, hallmark at 98, shelf at 138.
    static let metaTop: CGFloat = 36
    static let textTop: CGFloat = 54
    static let hallmarkTop: CGFloat = 98
    static let shelfTop: CGFloat = NotchLayout.hubBase - rowTop
    /// Without the words and hallmark the shelf follows the meta row (S13 with "Show last dictation" off).
    static let shelfTopShort: CGFloat = NotchLayout.hubBaseShort - rowTop
    /// The leading mark's right edge and the trailing reading's left edge sit 6 pt from the housing.
    static let wingGap: CGFloat = 6
    /// The leading mark's ribbon, the visible width of the 28 pt mark frame.
    static let ribbonWidth: CGFloat = 18
    /// Between the ribbon and the meeting dot outside it (D1).
    static let meetingDotGap: CGFloat = 10
    /// The settled paused meeting's `pause.fill`, alone in the 24 pt wing.
    static let meetingPauseSide: CGFloat = 10
}

/// What the island's controls do. The App routes each to the same backend as its status menu item.
public struct NotchContentActions {
    public var perform: (DialAction) -> Void
    public var performTranscript: (DialAction, UUID) -> Void
    /// A click on a shelf row's body opens that dictation in Dictations.
    public var openRow: (String) -> Void
    public var copyRow: (String) -> Void

    public init(
        perform: @escaping (DialAction) -> Void = { _ in }, openRow: @escaping (String) -> Void = { _ in },
        copyRow: @escaping (String) -> Void = { _ in },
        performTranscript: @escaping (DialAction, UUID) -> Void = { _, _ in }
    ) {
        self.perform = perform
        self.openRow = openRow
        self.copyRow = copyRow
        self.performTranscript = performTranscript
    }
}

/// The island's content (improve-notch-island D12 to D16): the wings' mark and reading, and the expanded body
/// (the dial's icon tools, meta row or hover caption, the last dictation's words, the condensed hallmark, the
/// shelf; or a notice's text, action and Close). It fills the panel and is masked by the hull's path, so it
/// draws only inside the shape. Dark in both appearances: the island is black.
public struct NotchContentView: View {
    private let state: NotchContentState
    private let level: @MainActor () -> Double
    private let actions: NotchContentActions
    private let meterActivity: NotchMeterActivity?

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        state: NotchContentState, level: @escaping @MainActor () -> Double = { -100 },
        actions: NotchContentActions = NotchContentActions(), meterActivity: NotchMeterActivity? = nil
    ) {
        self.state = state
        self.level = level
        self.actions = actions
        self.meterActivity = meterActivity
    }

    private var metrics: NotchMetrics { state.metrics }
    private var reduceMotion: Bool { state.reduceMotion || systemReduceMotion }
    private var center: CGFloat { state.panelSize.width / 2 }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            leadingWing
            trailingWing
            bodyContent
        }
        .frame(width: state.panelSize.width, height: state.panelSize.height, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Wings

    @ViewBuilder private var leadingWing: some View {
        if let leading = state.leading {
            let side: CGFloat = 28
            Group {
                switch leading {
                case .live(let model):
                    NotchWingMark(
                        model: model, level: level, ribbonHeight: 18, ghostOpacity: HaloTokens.Island.ghostOpacity,
                        warmingSince: state.warmingSince, meterActivity: meterActivity
                    )
                    .overlay(alignment: .bottomTrailing) {
                        // S5: the pause badge on the mark's corner, in ink-2 (never gold); a paused meeting's mark
                        // carries it too (add-notch-meetings D1).
                        if case .paused = model.kind.glyphKind {
                            MarkBadge(symbol: "pause.circle.fill", tint: HaloTokens.Color.ink2)
                                .offset(x: -1, y: -1)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: HaloTokens.Motion.quick), value: model.kind)
                case .still(let badge):
                    NoticeMarkView(role: badge, badgeSide: state.badgeSide)
                }
            }
            .frame(width: side, height: side)
            // The 18 pt ribbon's right edge 6 pt from the housing, centred in the band.
            .offset(
                x: center - metrics.n / 2 - NotchContentState.wingGap - 9 - side / 2,
                y: metrics.h / 2 - side / 2)
        }
        if let dot = state.meetingDot, let frame = state.meetingDotFrame {
            meetingDot(dot, alone: state.leading == nil)
                .frame(width: frame.width, height: frame.height)
                .offset(x: center + frame.minX, y: frame.minY)
        }
    }

    /// The meeting's dot: never animated, never gold while paused, hidden from VoiceOver (the island's value says it).
    @ViewBuilder private func meetingDot(_ dot: NotchContentState.MeetingDot, alone: Bool) -> some View {
        switch dot {
        case .recording:
            RecordingDot(token: HaloTokens.Color.goldInk)
        case .paused where alone:
            Image(systemName: "pause.fill")
                .font(.system(size: NotchContentState.meetingPauseSide, weight: .bold))
                .foregroundStyle(HaloTokens.Color.ink3.color)
                .transaction { $0.animation = nil }
                .accessibilityHidden(true)
        case .paused:
            RecordingDot(token: HaloTokens.Color.ink3)
        }
    }

    @ViewBuilder private var trailingWing: some View {
        let x = center + state.trailingWingX
        if state.contentShown, case .dial(let dial) = state.body, let figure = dial.statusFigure {
            if let frame = state.statusFigureButtonFrame {
                statusFigureButton(figure, size: frame.size)
                    .offset(x: center + frame.minX, y: frame.minY)
            }
        } else if let trailing = state.trailing {
            ZStack(alignment: .leading) { reading(trailing) }
                .frame(height: metrics.h)
                .offset(x: x, y: 0)
                .animation(.easeOut(duration: HaloTokens.Motion.contentOut), value: state.trailingLifted)
                // The latency reading lands at once under Reduce Motion (`stamp` instant); the chevron keeps its
                // cross-fade, which is opacity, not motion (report 17 §6.2).
                .animation(
                    reduceMotion && Self.isText(trailing) ? nil : .easeOut(duration: HaloTokens.Motion.quick),
                    value: trailing)
        }
    }

    private static func isText(_ trailing: NotchContentState.Trailing) -> Bool {
        if case .text = trailing { return true }
        return false
    }

    @ViewBuilder private func reading(_ trailing: NotchContentState.Trailing) -> some View {
        let tint = state.trailingLifted ? HaloTokens.Color.ink : HaloTokens.Color.ink2
        switch trailing {
        case .text(let text):
            Text(text)
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(timerTint ?? tint.color)
                .fixedSize()
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 16, height: 16)
                .foregroundStyle(tint.color)
                .id(name)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
    }

    private var timerTint: Color? {
        if case .live(let model) = state.leading, case .paused = model.kind {
            return HaloTokens.Color.ink3.color
        }
        return nil
    }

    private func statusFigureButton(_ figure: StatusFigure, size: CGSize) -> some View {
        Button {
            actions.perform(figure.action)
        } label: {
            Group {
                if let text = figure.figure {
                    Text(text)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .fixedSize()
                } else {
                    Image(systemName: figure.symbol)
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            .foregroundStyle(statusTint(figure).color)
            .frame(width: size.width, height: size.height, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(figure.label)
        .accessibilityLabel(figure.label)
    }

    private func statusTint(_ figure: StatusFigure) -> ColorToken {
        if case .notice(let notice) = figure { return NoticeMarkView.tint(notice.role) }
        return HaloTokens.Color.ink2
    }

    // MARK: Body

    @ViewBuilder private var bodyContent: some View {
        let column = state.column
        let top = metrics.t + NotchContentState.rowTop
        switch state.body {
        case .none:
            EmptyView()
        case .notice(let notice):
            noticeBody(notice, width: column.width)
                .offset(x: column.x, y: top)
        case .dial(let dial):
            dialBody(dial, width: column.width)
                .offset(x: column.x, y: top)
        }
    }

    private func dialBody(_ dial: NotchContentState.Dial, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            controlsRow(dial.slots)
                .modifier(bodyMotion(group: 1))
            Group {
                metaRow(dial.meta)
                    .offset(y: NotchContentState.metaTop)
                if let text = dial.text {
                    words(text, width: width)
                        .offset(y: NotchContentState.textTop)
                }
                if let hallmark = dial.hallmark {
                    HallmarkView(text: hallmark.text, style: .condensed, help: hallmark.help)
                        .offset(y: NotchContentState.hallmarkTop)
                }
                if !dial.shelf.isEmpty {
                    shelf(dial.shelf, width: width)
                        .offset(y: dial.text == nil ? NotchContentState.shelfTopShort : NotchContentState.shelfTop)
                }
            }
            .modifier(bodyMotion(group: 2))
        }
        .frame(width: width, alignment: .topLeading)
    }

    private func controlsRow(_ slots: [DialSlot?]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(slots.enumerated()), id: \.offset) { index, slot in
                if let slot {
                    iconButton(slot, focused: state.focus == .slot(index))
                        .offset(x: state.controlSlotFrame(index).x)
                }
            }
        }
        .frame(height: 28, alignment: .topLeading)
    }

    /// The meta row, or the hovered (or focused) control's caption in its place.
    @ViewBuilder private func metaRow(_ meta: NotchContentState.Meta) -> some View {
        Group {
            if let slot = state.captionSlot {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Text(slot.label)
                        .haloTextStyle(HaloTokens.Typography.caption)
                    if slot.enabled, let chord = slot.chord {
                        Text(chord).haloTextStyle(HaloTokens.Typography.monoMeta)
                    }
                    if slot.enabled, let hint = slot.alternateHint {
                        Text(hint).haloTextStyle(HaloTokens.Typography.caption)
                    }
                }
            } else {
                Text(meta.text)
                    .haloTextStyle(HaloTokens.Typography.caption)
            }
        }
        .foregroundStyle(HaloTokens.Color.ink2.color)
        .lineLimit(1)
        .fixedSize()
        .frame(height: 16)
    }

    /// Two lines of SF 13/18, cut at a word boundary; the full words are the help tag and the VoiceOver label.
    private func words(_ text: String, width: CGFloat) -> some View {
        Text(WordCut.cut(text, lines: 2, width: width, measure: NotchShelf.measure))
            .font(.system(size: 13))
            .lineHeight(.exact(points: 18))
            .foregroundStyle(HaloTokens.Color.ink.color)
            .lineLimit(2)
            .frame(width: width, height: 36, alignment: .topLeading)
            .help(text)
            .accessibilityLabel(text)
    }

    private func shelf(_ items: [NotchShelf.Item], width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let focused = state.focus == .shelfRow(index)
                shelfRow(item, lit: focused || state.hoveredRow == item.id, focused: focused, width: width)
            }
        }
    }

    private func shelfRow(_ item: NotchShelf.Item, lit: Bool, focused: Bool, width: CGFloat) -> some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            if !item.time.isEmpty {
                Text(item.time)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .lineLimit(1)
                    .frame(width: NotchShelf.timeGutter, alignment: .leading)
            }
            Text(item.text)
                .font(.system(size: 13))
                .foregroundStyle((item.style == .words ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color)
                .lineLimit(1)
            Spacer(minLength: 0)
            if item.showsCopy {
                let copyLabel = item.copyConfirmed ? DictationsCopy.copied : DictationsCopy.copy
                Button {
                    actions.copyRow(item.id)
                } label: {
                    DictationCopyGlyph(copied: item.copyConfirmed)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(HaloTokens.Color.sunken.color))
                }
                .buttonStyle(.plain)
                .help(copyLabel)
                .accessibilityLabel(copyLabel)
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.xs)
        .frame(width: width, height: HaloTokens.Island.shelfRow)
        .background {
            RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                .fill(lit ? HaloTokens.Color.sidebarSelection.color : .clear)
        }
        .overlay {
            if focused { focusRing(cornerRadius: HaloTokens.Radius.lg) }
        }
        .animation(.easeOut(duration: HaloTokens.Motion.contentOut), value: lit)
        .contentShape(Rectangle())
        .onTapGesture { actions.openRow(item.id) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .modifier(CopyAction(enabled: item.accessibilityActions.contains("Copy")) { actions.copyRow(item.id) })
    }

    private func noticeBody(_ notice: HaloNotice, width: CGFloat) -> some View {
        let slots = state.noticeSlots
        let textWidth = width - 60 - HaloTokens.Spacing.sm
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                    .frame(height: 16, alignment: .leading)
                    .accessibilityLabel(notice.accessibilityTitle)
                if let detail = notice.detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                        .frame(height: 16, alignment: .leading)
                        .accessibilityLabel(notice.accessibilityDetail ?? detail)
                }
            }
            .frame(width: textWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
            ForEach(Array(slots.enumerated()), id: \.offset) { index, slot in
                if let slot {
                    iconButton(slot, focused: state.focus == .slot(index))
                        .offset(x: state.controlSlotFrame(index).x)
                }
            }
        }
        .frame(width: width, alignment: .topLeading)
        // One group: the title, then the detail, then the action and Close as buttons (report 17 §6.1).
        .accessibilityElement(children: .contain)
        .accessibilityLabel(notice.accessibilityTitle)
        .modifier(bodyMotion(group: 1))
    }

    // MARK: Controls

    private func iconButton(_ slot: DialSlot, focused: Bool) -> some View {
        let hovered = state.hoveredControl == slot.id
        return Button {
            let action = slot.action(option: NSEvent.modifierFlags.contains(.option))
            switch action {
            case .pasteLast, .copyLast, .pasteLastAsSpoken, .copyLastAsSpoken:
                if case .dial(let dial) = state.body, let session = dial.transcriptSession {
                    actions.performTranscript(action, session)
                }
            default:
                actions.perform(action)
            }
        } label: {
            Image(systemName: slot.symbol)
                .font(.system(size: 13, weight: .semibold))
        }
        .buttonStyle(
            NotchIconButtonStyle(
                primary: slot.primary, hovered: hovered, latched: slot.pressed, enabled: slot.enabled,
                increaseContrast: state.increaseContrast)
        )
        .disabled(!slot.enabled)
        .overlay {
            if focused { focusRing(cornerRadius: HaloTokens.Radius.lg + 2).padding(-2) }
        }
        .help(slot.help)
        .accessibilityLabel(slot.label)
        .accessibilityHint(slot.alternateDescription ?? "")
    }

    private func focusRing(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(HaloTokens.Color.border.highContrast.color, lineWidth: 2)
            .allowsHitTesting(false)
    }
}

/// The notch's icon button (D10, D12): 28 × 28 (40 × 28 for the primary), radius 8. Glyph ink-2 on `sunken`,
/// hovered ink on `sidebar-selection`; the primary on graphite with an `on-graphite` glyph; pressed (or
/// latched, Recent while the hub is open) `control-pressed`; disabled ink-3. No scale, glow or gold.
struct NotchIconButtonStyle: ButtonStyle {
    var primary: Bool
    var hovered: Bool
    var latched: Bool
    var enabled: Bool
    var increaseContrast: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed || latched
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
        return configuration.label
            .foregroundStyle(glyph(pressed: pressed).color)
            .frame(width: primary ? 40 : 28, height: 28)
            .background(shape.fill(well(pressed: pressed).color))
            .overlay {
                if increaseContrast {
                    shape.strokeBorder(HaloTokens.Color.border.highContrast.color, lineWidth: 1)
                }
            }
            .contentShape(shape)
            .animation(.easeOut(duration: HaloTokens.Motion.contentOut), value: hovered)
    }

    private func glyph(pressed: Bool) -> ColorToken {
        guard enabled else { return HaloTokens.Color.ink3 }
        if primary { return HaloTokens.Color.onGraphite }
        return hovered || pressed ? HaloTokens.Color.ink : HaloTokens.Color.ink2
    }

    private func well(pressed: Bool) -> ColorToken {
        if pressed, enabled { return HaloTokens.Color.controlPressed }
        if primary, enabled { return hovered ? HaloTokens.Color.graphiteHover : HaloTokens.Color.graphite }
        return hovered && enabled ? HaloTokens.Color.sidebarSelection : HaloTokens.Color.sunken
    }
}

/// A shelf row's "Copy" accessibility action, so hover is never the only path (D15).
private struct CopyAction: ViewModifier {
    let enabled: Bool
    let copy: () -> Void

    func body(content: Content) -> some View {
        if enabled { content.accessibilityAction(named: "Copy", copy) } else { content }
    }
}

extension NotchContentView {
    fileprivate func bodyMotion(group: Int) -> NotchBodyMotion {
        NotchBodyMotion(
            shown: state.contentShown, animateEntrance: state.animatesBodyEntrance,
            group: group, reduceMotion: reduceMotion)
    }
}

private struct NotchBodyMotion: ViewModifier {
    let shown: Bool
    let animateEntrance: Bool
    let group: Int
    let reduceMotion: Bool
    @State private var mounted = false

    /// Content arriving in an expanded shape (D9): group 1 at `lead` (60 ms), group 2 at 100 ms, each over
    /// `quick` (140 ms) with a 2 pt rise; leaving is `contentOut` (100 ms) at once. Reduce Motion: 120 ms of
    /// opacity both ways, no rise and no groups (report 17 §6.2).
    func body(content: Content) -> some View {
        let visible = shown && (!animateEntrance || mounted)
        let delay = group == 1 ? HaloTokens.Motion.lead : 0.1
        let animation: Animation =
            if reduceMotion {
                .easeOut(duration: HaloTokens.Motion.reduceMotionFade)
            } else if visible {
                .easeOut(duration: HaloTokens.Motion.quick).delay(delay)
            } else {
                .easeOut(duration: HaloTokens.Motion.contentOut)
            }
        return content.opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : HaloTokens.Island.contentRise)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
            .animation(animation, value: visible)
            .task {
                await Task.yield()
                if !Task.isCancelled { mounted = true }
            }
    }
}
