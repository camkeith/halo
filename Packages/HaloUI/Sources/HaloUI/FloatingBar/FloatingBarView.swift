import SwiftUI

/// The floating dictation bar, and the meeting bar (add-meeting-capture D15). It takes a value state and its actions
/// (`open` runs the action of a notice that offers one, or opens the meeting from its body; a meeting notice's
/// buttons call `noticeAction`). The level closure is read by the hourglass on a display link while listening or
/// recording, and is not observed by SwiftUI.
/// `rehearsal` draws the same shapes and motion without gold, for the onboarding demo and practice, which do not
/// listen (add-onboarding-shortcuts D6); the live panel never sets it. `hovered` starts with the pointer over the bar,
/// for snapshots.
public struct FloatingBarView: View {
    private let model: FloatingBarModel
    private let level: @MainActor () -> Double
    private let rehearsal: Bool
    private let pause: () -> Void
    private let hide: () -> Void
    private let open: () -> Void
    /// The recorded pause chord as macOS writes it ("⌃⇧Space"), named in the Pause tag; nil when none is recorded.
    private let pauseShortcut: String?
    private let stop: () -> Void
    private let noticeAction: (MeetingNoticeAction) -> Void
    /// True when the host draws the material behind the bar and the shadow around it (the live `FloatingBarPanel`).
    /// The view then is the bar alone, with no room around it, and draws the stone tint as a plain fill instead of its
    /// own glass, which in that clear panel adapts to the windows behind it and washed a light bar over a dark window
    /// out to 2.60:1 (DESIGN.md, Reduce Transparency; issue #118).
    private let hostMaterial: Bool
    /// The pointer came over the bar or left it, for a host that draws the shadow (`FloatingBarShadow`).
    private let hoverChanged: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    /// The bar's lifted tone and shadow.
    @State private var hovering: Bool
    /// Pause and Hide, which fade in after the lift.
    @State private var showsControls: Bool
    @State private var trace = HoverTrace()

    public init(
        model: FloatingBarModel,
        level: @escaping @MainActor () -> Double,
        pause: @escaping () -> Void,
        hide: @escaping () -> Void,
        open: @escaping () -> Void = {},
        stop: @escaping () -> Void = {},
        noticeAction: @escaping (MeetingNoticeAction) -> Void = { _ in },
        hostMaterial: Bool = false,
        rehearsal: Bool = false,
        pauseShortcut: String? = nil,
        hovered: Bool = false,
        hoverChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        _hovering = State(initialValue: hovered)
        _showsControls = State(initialValue: hovered)
        self.model = model
        self.level = level
        self.rehearsal = rehearsal
        self.pause = pause
        self.hide = hide
        self.open = open
        self.pauseShortcut = pauseShortcut
        self.stop = stop
        self.noticeAction = noticeAction
        self.hostMaterial = hostMaterial
        self.hoverChanged = hoverChanged
    }

    private var motionReduced: Bool { reduceMotion || model.reduceMotion }
    private var badgeAnimation: Animation {
        .easeOut(duration: motionReduced ? FloatingBarMotion.reduceMotion : FloatingBarMotion.pausedSettle)
    }
    private var barSize: CGSize { model.size(at: Date()) }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
    }

    public var body: some View {
        Group {
            if hostMaterial {
                plate
            } else {
                GlassEffectContainer {
                    plate.barShadow(hovering: hovering)
                }
                .padding(FloatingBarFrame.shadowMargin)
            }
        }
        .onHover(perform: hover)
    }

    /// The bar lifts one neutral tone, then its controls fade in (add-small-requests D5). A paused mark also draws its
    /// figure-eight once; a mark that follows the voice or the streak is never interrupted.
    private func hover(_ inside: Bool) {
        if inside {
            trace.enter(at: Date(), plays: model.kind.tracesOnHover && !motionReduced)
        } else {
            trace.leave(at: Date())
        }
        let tone =
            motionReduced
            ? FloatingBarMotion.reduceMotion : inside ? HaloTokens.Motion.hoverIn : HaloTokens.Motion.hoverOut
        withAnimation(.easeOut(duration: tone)) { hovering = inside }
        withAnimation(.easeOut(duration: tone).delay(inside ? tone : 0)) { showsControls = inside }
        hoverChanged(inside)
    }

    private var tint: ColorToken { hovering ? HaloTokens.Color.barTintHover : HaloTokens.Color.barTint }

    @ViewBuilder private var content: some View {
        switch model.kind {
        case .meetingNotice(let notice):
            meetingNoticeRow(notice)
        case .notice(let notice):
            noticeRow(notice)
        case .meeting(let state):
            meetingRow(state)
        default:
            if model.markOnly {
                well.accessibilityElement(children: .ignore)
                    .accessibilityLabel(model.accessibilityLabel)
            } else {
                meterRow
            }
        }
    }

    private var meterRow: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: HaloTokens.Spacing.sm) {
                well
                if let label = model.visibleLabel {
                    // A Writing note reads quieter than a state name (add-model-self-test D16).
                    let tone = model.writingNote == nil ? HaloTokens.Color.ink : HaloTokens.Color.ink2
                    Text(label)
                        .haloTextStyle(HaloTokens.Typography.label)
                        .foregroundStyle(tone.color)
                        .lineLimit(1)
                }
                if let code = model.languageCode {
                    // Ink, never gold: the code is neither listening nor provenance.
                    Text(code)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                if showsTimer(at: context.date) {
                    Text(model.timerText(at: context.date))
                        .haloTextStyle(HaloTokens.Typography.monoTimer)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                        // With no button after it, the timer needs its own air.
                        .padding(.trailing, model.usesNarrowWidth ? HaloTokens.Spacing.xs : 0)
                }
                if model.showsPause(hovering: showsControls) {
                    BarIconButton(
                        label: model.pauseAccessibilityLabel, help: model.pauseHelp(shortcut: pauseShortcut),
                        systemName: pauseSymbol, reduceMotion: motionReduced, action: pause
                    )
                    .transition(.opacity)
                }
                if model.showsHide(hovering: showsControls) {
                    BarIconButton(
                        label: model.hideAccessibilityLabel, help: model.hideHelp, systemName: "eye.slash",
                        reduceMotion: motionReduced, action: hide
                    )
                    .transition(.opacity)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(model.accessibilityLabel)
        }
    }

    /// Meeting recording (DESIGN.md states table): the hourglass, the solid dot, the Recording label, the meeting
    /// timer (`MeetingBarState.timerText`), Pause or Resume and Stop. The body opens the meeting. The fill carries the motion; the dot never moves.
    private func meetingRow(_ state: MeetingBarState) -> some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            well
            HStack(spacing: HaloTokens.Spacing.xs) {
                RecordingDot(token: state.dotToken)
                Text(state.label)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(state.timerText)
                .haloTextStyle(HaloTokens.Typography.monoTimer)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .lineLimit(1)
                .accessibilityLabel(state.timerText)
            BarIconButton(
                label: state.pauseAccessibilityLabel, help: state.pauseAccessibilityLabel,
                systemName: state.isPaused ? "play.fill" : "pause.fill", reduceMotion: motionReduced, action: pause)
            BarIconButton(
                label: MeetingBarState.stopAccessibilityLabel, help: MeetingBarState.stopAccessibilityLabel,
                systemName: "stop.fill", reduceMotion: motionReduced, action: stop)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state.accessibilityLabel)
        .accessibilityAction(named: "Open meeting", open)
    }

    /// A meeting notice: the status glyph (or, on the consent reminder, the gold dot and "Recording"), the text, and
    /// one button per action.
    private func meetingNoticeRow(_ notice: MeetingNotice) -> some View {
        HStack(alignment: .center, spacing: HaloTokens.Spacing.sm) {
            if notice.showsRecordingDot {
                HStack(spacing: HaloTokens.Spacing.xs) {
                    RecordingDot(token: HaloTokens.Color.goldInk)
                    Text("Recording")
                        .haloTextStyle(HaloTokens.Typography.label)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .lineLimit(1)
                        .fixedSize()
                }
            } else {
                StatusGlyph(notice.status)
            }
            Text(notice.message)
                .haloTextStyle(HaloTokens.Typography.label)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            ForEach(notice.actions, id: \.self) { action in
                Button(action.rawValue) { noticeAction(action) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.md)
        .accessibilityElement(children: notice.actions.isEmpty ? .combine : .contain)
        .accessibilityLabel(notice.accessibilityLabel)
    }

    private var well: some View {
        ZStack {
            Capsule().fill(HaloTokens.Color.surface.color)
            mark
        }
        .frame(width: FloatingBarFrame.wellSize.width, height: FloatingBarFrame.wellSize.height)
        .overlay(alignment: .bottomTrailing) {
            if showsBadge {
                PauseBadge()
                    .offset(x: -2, y: 2)
                    .transition(motionReduced ? .opacity : .offset(y: 4).combined(with: .opacity))
            }
        }
        .animation(badgeAnimation, value: showsBadge)
    }

    private var mark: some View {
        LiveMarkView(model: model, level: level, rehearsal: rehearsal, trace: trace.count)
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
    }

    private var showsBadge: Bool {
        if case .paused = model.kind.glyphKind { return !motionReduced }
        return false
    }

    private var pauseSymbol: String {
        if case .paused = model.kind { "play.fill" } else { "pause.fill" }
    }

    private func showsTimer(at date: Date) -> Bool {
        guard model.showsTimer(at: date) else { return false }
        if model.usesNarrowWidth, showsControls { return false }
        return true
    }

    /// The notice card (improve-notch-island D16): the badged ink-3 still mark, the title and detail on up to two
    /// lines each in a 224 pt column, never truncated, and the action as a 28 pt icon button whose verb is its
    /// help tag, VoiceOver label and a caption line under the detail.
    private func noticeRow(_ notice: HaloNotice) -> some View {
        HStack(alignment: .center, spacing: HaloTokens.Spacing.sm) {
            NoticeMarkView(role: notice.role, ring: HaloTokens.Color.barTint)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(notice.title)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(notice.accessibilityTitle)
                if let detail = notice.detail {
                    Text(detail)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(notice.accessibilityDetail ?? detail)
                }
                if let action = notice.action {
                    Text(action.caption)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: FloatingBarFrame.noticeTextColumn, alignment: .leading)
            .accessibilityElement(children: .combine)
            ZStack {
                if let action = notice.action {
                    BarIconButton(
                        label: action.verb, help: action.verb, systemName: action.symbol, reduceMotion: motionReduced,
                        action: open)
                }
            }
            .frame(width: 28, height: 28)
        }
        // With the plate's 4 pt, 12 pt from the card's rounded ends.
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .padding(.vertical, HaloTokens.Spacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.accessibilityLabel)
    }

    /// The rehearsal bar sits on the onboarding plate's stone, so it takes the solid plate: glass there has nothing
    /// to refract and, in the window captures, drew over the mark and the label.
    @ViewBuilder private var plate: some View {
        let foreground =
            content
            .padding(HaloTokens.Spacing.xs)
            .frame(width: barSize.width, height: barSize.height)
        if reduceTransparency || rehearsal {
            foreground.background {
                shape.fill(tint.color)
                    .overlay(shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1))
            }
        } else if hostMaterial {
            foreground.background { shape.fill(tint.color.opacity(0.92)) }
                .overlay { contrastEdge }
        } else {
            foreground
                .glassEffect(
                    .regular.tint(tint.color.opacity(0.92)).interactive(),
                    in: shape
                )
                .overlay { contrastEdge }
        }
    }

    /// Increase Contrast draws the bar's edge on glass too.
    @ViewBuilder private var contrastEdge: some View {
        if contrast == .increased {
            shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1).allowsHitTesting(false)
        }
    }
}

extension View {
    /// DESIGN.md, "Shadows have an offset": 0 1 2 at 12 percent and 0 6 20 at 18, deeper under the pointer.
    fileprivate func barShadow(hovering: Bool) -> some View {
        shadow(color: .black.opacity(hovering ? 0.16 : 0.12), radius: 1, y: 1)
            .shadow(color: .black.opacity(hovering ? 0.26 : 0.18), radius: 10, y: 6)
    }
}

/// The bar's shadow alone, for the panel around the live bar's own (`FloatingBarFrame.shadowFrame`): nothing is drawn
/// where the bar is, so the shadow never darkens its material.
public struct FloatingBarShadow: View {
    private let hovering: Bool
    private let reduceMotion: Bool

    public init(hovering: Bool = false, reduceMotion: Bool = false) {
        self.hovering = hovering
        self.reduceMotion = reduceMotion
    }

    public var body: some View {
        let tone =
            reduceMotion
            ? FloatingBarMotion.reduceMotion : hovering ? HaloTokens.Motion.hoverIn : HaloTokens.Motion.hoverOut
        Self.bar
            .barShadow(hovering: hovering)
            .padding(FloatingBarFrame.shadowMargin)
            .mask { Surround().fill(style: FillStyle(eoFill: true)) }
            .animation(.easeOut(duration: tone), value: hovering)
            .accessibilityHidden(true)
    }

    private static let bar = RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)

    /// The panel without the bar's own shape.
    private struct Surround: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path(rect)
            path.addPath(
                bar.path(in: rect.insetBy(dx: FloatingBarFrame.shadowMargin, dy: FloatingBarFrame.shadowMargin)))
            return path
        }
    }
}

/// Pause, Resume, Hide and a notice's action: a glyph on the surface well. Hover steps the fill to sunken, pressing
/// one step deeper; a tag names the action and its shortcut. Never gold, never scaled.
private struct BarIconButton: View {
    let label: String
    let help: String
    let systemName: String
    let reduceMotion: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HaloTokens.Color.ink.color)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(BarIconButtonStyle(hovering: hovering))
        .onHover { inside in
            let duration = reduceMotion ? 0 : (inside ? HaloTokens.Motion.wind : HaloTokens.Motion.quick)
            withAnimation(.easeOut(duration: duration)) { hovering = inside }
        }
        .help(help)
        .accessibilityLabel(label)
    }
}

private struct BarIconButtonStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
        let fill =
            configuration.isPressed
            ? HaloTokens.Color.controlPressed : hovering ? HaloTokens.Color.sunken : HaloTokens.Color.surface
        configuration.label
            .background(shape.fill(fill.color))
            .contentShape(shape)
    }
}

/// Two bars on a disc, in ink-2 on the well's surface. It sits on the well's corner and is not gold.
private struct PauseBadge: View {
    var body: some View {
        ZStack {
            Circle().fill(HaloTokens.Color.ink2.color)
            HStack(spacing: 1.5) {
                RoundedRectangle(cornerRadius: 0.4).frame(width: 1.4, height: 4)
                RoundedRectangle(cornerRadius: 0.4).frame(width: 1.4, height: 4)
            }
            .foregroundStyle(HaloTokens.Color.surface.color)
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}

/// The meeting's solid 8 pt dot: gold while recording (gold means listening), ink-3 while paused. No pulse, no
/// animation: a color change is a plain swap.
struct RecordingDot: View {
    var token: ColorToken

    var body: some View {
        Circle()
            .fill(token.color)
            .frame(width: MeetingBarState.dotSize, height: MeetingBarState.dotSize)
            .transaction { $0.animation = nil }
            .accessibilityHidden(true)
    }
}
