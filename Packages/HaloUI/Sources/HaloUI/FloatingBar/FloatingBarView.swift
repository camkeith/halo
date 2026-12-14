import SwiftUI

/// The floating dictation bar. It takes a value state and its actions (`open` runs the action of a notice that
/// offers one).
/// The level closure is read by the hourglass on a display link while listening, and is not observed by SwiftUI.
/// `rehearsal` draws the same shapes and motion without gold, for the onboarding demo and practice, which do not
/// listen (add-onboarding-shortcuts D6); the live panel never sets it.
public struct FloatingBarView: View {
    private let model: FloatingBarModel
    private let level: @MainActor () -> Double
    private let rehearsal: Bool
    private let pause: () -> Void
    private let hide: () -> Void
    private let open: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false

    public init(
        model: FloatingBarModel,
        level: @escaping @MainActor () -> Double,
        pause: @escaping () -> Void,
        hide: @escaping () -> Void,
        open: @escaping () -> Void = {},
        rehearsal: Bool = false
    ) {
        self.model = model
        self.level = level
        self.rehearsal = rehearsal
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

    private var mark: some View {
        LiveMarkView(model: model, level: level, rehearsal: rehearsal)
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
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

    /// The rehearsal bar sits on the onboarding plate's stone, so it takes the solid plate: glass there has nothing
    /// to refract and, in the window captures, drew over the mark and the label.
    @ViewBuilder private var plate: some View {
        let foreground =
            content
            .padding(HaloTokens.Spacing.xs)
            .frame(width: model.size.width, height: model.size.height)
        if reduceTransparency || rehearsal {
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
