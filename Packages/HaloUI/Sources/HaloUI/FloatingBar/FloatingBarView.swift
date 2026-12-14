import SwiftUI

/// The floating dictation bar, and the meeting bar (add-meeting-capture D15). It takes a value state and its actions
/// (`open` is a notice's action: Open, Undo or Add, or a meeting's body; `cancel` is a confirmation's Cancel; each
/// acts only on a notice that offers it). The level closure is read by the hourglass on a display link while
/// listening or recording, and is not observed by SwiftUI.
public struct FloatingBarView: View {
    private let model: FloatingBarModel
    private let level: @MainActor () -> Double
    private let pause: () -> Void
    private let hide: () -> Void
    private let open: () -> Void
    private let cancel: () -> Void
    private let stop: () -> Void
    private let noticeAction: (MeetingNoticeAction) -> Void
    /// True when the host draws the material behind the bar (the live `FloatingBarPanel`). The view then draws the
    /// stone tint as a plain fill instead of its own glass, which in that clear panel adapts to the windows behind it
    /// and washed a light bar over a dark window out to 2.60:1 (DESIGN.md, Reduce Transparency; issue #118).
    private let hostMaterial: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    public init(
        model: FloatingBarModel,
        level: @escaping @MainActor () -> Double,
        pause: @escaping () -> Void,
        hide: @escaping () -> Void,
        open: @escaping () -> Void = {},
        cancel: @escaping () -> Void = {},
        stop: @escaping () -> Void = {},
        noticeAction: @escaping (MeetingNoticeAction) -> Void = { _ in },
        hostMaterial: Bool = false
    ) {
        self.model = model
        self.level = level
        self.pause = pause
        self.hide = hide
        self.open = open
        self.cancel = cancel
        self.stop = stop
        self.noticeAction = noticeAction
        self.hostMaterial = hostMaterial
    }

    private var motionReduced: Bool { reduceMotion || model.reduceMotion }
    private var badgeAnimation: Animation {
        .easeOut(duration: motionReduced ? FloatingBarMotion.reduceMotion : FloatingBarMotion.pausedSettle)
    }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
    }

    public var body: some View {
        GlassEffectContainer {
            plate
                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
        }
        .padding(FloatingBarFrame.shadowMargin)
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var content: some View {
        switch model.kind {
        case .notice(.meeting(let notice)):
            meetingNoticeRow(notice)
        case .notice(let notice):
            noticeRow(notice)
        case .meeting(let state):
            meetingRow(state)
        default:
            meterRow
        }
    }

    /// Meeting recording (DESIGN.md states table): the hourglass, the solid dot, "Recording", the `h:mm:ss` timer,
    /// Pause or Resume and Stop. The body opens the meeting. The fill carries the motion; the dot never moves.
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
            iconButton(
                state.pauseAccessibilityLabel, systemName: state.isPaused ? "play.fill" : "pause.fill", action: pause)
            iconButton(MeetingBarState.stopAccessibilityLabel, systemName: "stop.fill", action: stop)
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

    private var meterRow: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: HaloTokens.Spacing.sm) {
                well
                if let label = model.visibleLabel {
                    Text(label)
                        .haloTextStyle(HaloTokens.Typography.label)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if showsTimer(at: context.date) {
                    Text(model.timerText(at: context.date))
                        .haloTextStyle(HaloTokens.Typography.monoTimer)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                }
                if model.showsPause(hovering: hovering) {
                    iconButton(
                        model.pauseAccessibilityLabel,
                        systemName: pauseSymbol,
                        action: pause)
                }
                if model.showsHide(hovering: hovering) {
                    iconButton(model.hideAccessibilityLabel, systemName: "eye.slash", action: hide)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(model.accessibilityLabel)
        }
    }

    private var well: some View {
        ZStack {
            RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                .fill(HaloTokens.Color.surface.color)
            mark
        }
        .frame(width: 28, height: 28)
        .overlay(alignment: .bottomTrailing) {
            if showsBadge {
                PauseBadge()
                    .offset(x: 4, y: 4)
                    .transition(motionReduced ? .opacity : .offset(y: 4).combined(with: .opacity))
            }
        }
        .animation(badgeAnimation, value: showsBadge)
    }

    @ViewBuilder private var mark: some View {
        if motionReduced {
            ReducedMotionMark(kind: model.kind, dark: colorScheme == .dark)
        } else {
            HourglassMark(model: model, level: level)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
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
        if model.usesNarrowWidth, hovering { return false }
        return true
    }

    private func noticeRow(_ notice: FloatingBarNotice) -> some View {
        HStack(alignment: .center, spacing: HaloTokens.Spacing.sm) {
            StatusGlyph(notice.status)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(notice.message)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = notice.detail {
                    Text(detail)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let title = notice.cancelTitle {
                Button(title, action: cancel)
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            }
            if let action = notice.actionTitle {
                Button(action, action: open)
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .accessibilityHint(notice.actionHint ?? "")
            }
        }
        // Clear of the bar's rounded ends, so the Open bezel never meets the edge.
        .padding(.horizontal, HaloTokens.Spacing.md)
        .accessibilityElement(children: notice.actionTitle == nil ? .combine : .contain)
        .accessibilityLabel(notice.message)
    }

    private func iconButton(_ label: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HaloTokens.Color.ink.color)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                        .fill(HaloTokens.Color.surface.color))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var plate: some View {
        let foreground =
            content
            .padding(HaloTokens.Spacing.xs)
            .frame(width: model.size.width, height: model.size.height)
        if reduceTransparency {
            foreground.background {
                shape.fill(HaloTokens.Color.barTint.color)
                    .overlay(shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1))
            }
        } else if hostMaterial {
            foreground.background { shape.fill(HaloTokens.Color.barTint.color.opacity(0.92)) }
        } else {
            foreground
                .glassEffect(
                    .regular.tint(HaloTokens.Color.barTint.color.opacity(0.92)).interactive(),
                    in: shape)
        }
    }
}

/// Reduce Motion stills. Listening, writing, ready and paused crossfade over 120 ms.
/// The panel's show and hide are not the only opacity.
private struct ReducedMotionMark: View {
    var kind: FloatingBarKind
    var dark: Bool

    var body: some View {
        let token = Self.token(kind, dark: dark)
        ZStack {
            if let image = FloatingBarGlyph.image(for: kind, dark: dark) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 28, height: 28)
                    .id(token)
                    .transition(.opacity)
            }
        }
        .frame(width: 28, height: 28)
        .animation(.easeOut(duration: FloatingBarMotion.reduceMotion), value: token)
        .accessibilityHidden(true)
    }

    private static func token(_ kind: FloatingBarKind, dark: Bool) -> String {
        let appearance = dark ? "dark" : "light"
        switch kind.glyphKind {
        case .listening(let labeled): return "listening-\(labeled)-\(appearance)"
        case .writing(let labeled): return "writing-\(labeled)-\(appearance)"
        case .ready(let labeled): return "ready-\(labeled)-\(appearance)"
        case .paused(let labeled): return "paused-\(labeled)-\(appearance)"
        case .notice: return "notice-\(appearance)"
        case .hidden, .meeting: return "hidden-\(appearance)"
        }
    }
}

struct HourglassMark: NSViewRepresentable {
    var model: FloatingBarModel
    var level: @MainActor () -> Double

    func makeNSView(context: Context) -> HourglassMarkView {
        let view = HourglassMarkView(frame: .zero)
        view.level = level
        view.apply(model)
        return view
    }

    func updateNSView(_ view: HourglassMarkView, context: Context) {
        view.level = level
        view.apply(model)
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
