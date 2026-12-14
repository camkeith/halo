import SwiftUI

/// The floating dictation bar. It takes a value state and its actions (`open` is a notice's action: Open, Undo or
/// Add; `cancel` is a confirmation's Cancel; each acts only on a notice that offers it).
/// The level closure is read by the hourglass on a display link while listening, and is not observed by SwiftUI.
public struct FloatingBarView: View {
    private let model: FloatingBarModel
    private let level: @MainActor () -> Double
    private let pause: () -> Void
    private let hide: () -> Void
    private let open: () -> Void
    private let cancel: () -> Void
    /// The recorded pause chord as macOS writes it ("⌃⇧Space"), named in the Pause tag; nil when none is recorded.
    private let pauseShortcut: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false

    public init(
        model: FloatingBarModel,
        level: @escaping @MainActor () -> Double,
        pause: @escaping () -> Void,
        hide: @escaping () -> Void,
        open: @escaping () -> Void = {},
        cancel: @escaping () -> Void = {},
        pauseShortcut: String? = nil
    ) {
        self.model = model
        self.level = level
        self.pause = pause
        self.hide = hide
        self.open = open
        self.cancel = cancel
        self.pauseShortcut = pauseShortcut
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
                    BarIconButton(
                        label: model.pauseAccessibilityLabel,
                        help: model.pauseHelp(shortcut: pauseShortcut),
                        systemName: pauseSymbol, reduceMotion: motionReduced, action: pause)
                }
                if model.showsHide(hovering: hovering) {
                    BarIconButton(
                        label: model.hideAccessibilityLabel, help: model.hideHelp, systemName: "eye.slash",
                        reduceMotion: motionReduced, action: hide)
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
        LiveMarkView(model: model, level: level)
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

    @ViewBuilder private var plate: some View {
        let foreground =
            content
            .padding(HaloTokens.Spacing.xs)
            .frame(width: barSize.width, height: barSize.height)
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

/// Pause, Resume and Hide: a glyph on the surface well. Hover steps the fill to sunken, pressing one step deeper; a
/// tag names the action and its shortcut. Never gold, never scaled.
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
