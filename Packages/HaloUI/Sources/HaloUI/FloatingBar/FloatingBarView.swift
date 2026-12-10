import SwiftUI

/// The floating dictation bar. It takes a value state and its actions (`open` runs the action of a notice that
/// offers one).
/// The level closure is read by the hourglass on a display link while listening, and is not observed by SwiftUI.
public struct FloatingBarView: View {
    private let model: FloatingBarModel
    private let level: @MainActor () -> Double
    private let pause: () -> Void
    private let hide: () -> Void
    private let open: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    public init(
        model: FloatingBarModel,
        level: @escaping @MainActor () -> Double,
        pause: @escaping () -> Void,
        hide: @escaping () -> Void,
        open: @escaping () -> Void = {}
    ) {
        self.model = model
        self.level = level
        self.pause = pause
        self.hide = hide
        self.open = open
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
        if case .notice(let notice) = model.kind {
            noticeRow(notice)
        } else if model.markOnly {
            well.accessibilityElement(children: .ignore)
                .accessibilityLabel(model.accessibilityLabel)
        } else {
            meterRow
        }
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
        if case .paused = model.kind { return !motionReduced }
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
                    iconButton(action.verb, systemName: action.symbol, action: open)
                        .help(action.verb)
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
struct ReducedMotionMark: View {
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
        switch kind {
        case .listening(let labeled): return "listening-\(labeled)-\(appearance)"
        case .writing(let labeled): return "writing-\(labeled)-\(appearance)"
        case .ready(let labeled): return "ready-\(labeled)-\(appearance)"
        case .paused(let labeled): return "paused-\(labeled)-\(appearance)"
        case .notice: return "notice-\(appearance)"
        case .hidden: return "hidden-\(appearance)"
        }
    }
}

struct HourglassMark: NSViewRepresentable {
    var model: FloatingBarModel
    var level: @MainActor () -> Double
    var ghostOpacity: CGFloat = FloatingBarMotion.ghostOpacity
    var warmingSince: TimeInterval? = nil
    var meterActivity: NotchMeterActivity? = nil

    func makeNSView(context: Context) -> HourglassMarkView {
        let view = HourglassMarkView(frame: .zero)
        view.level = level
        view.meterActivity = meterActivity
        view.ghostOpacity = ghostOpacity
        view.apply(model, warmingSince: warmingSince)
        return view
    }

    func updateNSView(_ view: HourglassMarkView, context: Context) {
        view.level = level
        view.meterActivity = meterActivity
        view.ghostOpacity = ghostOpacity
        view.apply(model, warmingSince: warmingSince)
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
