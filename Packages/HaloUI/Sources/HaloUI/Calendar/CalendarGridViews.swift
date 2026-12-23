import AppKit
import SwiftUI

/// A calendar color for both appearances, as the block, the swatch and the popover's calendar row draw it (D5, L11).
/// User data, shown exactly as given, only on stripes, tints and swatches.
public struct CalendarSwatch: Hashable, Sendable {
    public var light: BlockRGB
    public var dark: BlockRGB

    public init(light: BlockRGB, dark: BlockRGB) {
        self.light = light
        self.dark = dark
    }

    public func rgb(dark isDark: Bool) -> BlockRGB { isDark ? dark : light }
}

extension EventBlockTextRole {
    /// The font the block draws a role in, the one `EventBlockFontMeasure` measures.
    func font(titleSize: CGFloat) -> Font {
        let scale = titleSize / HaloTokens.Typography.callout.size
        switch self {
        case .title: return .system(size: titleSize, weight: .semibold)
        case .time:
            let mono = HaloTokens.Typography.monoMeta
            return Font(CTFontCreateCopyWithAttributes(HaloFonts.ctFont(for: mono), mono.size * scale, nil, nil))
        case .location: return .system(size: HaloTokens.Typography.caption.size * scale)
        }
    }
}

/// One event block (D5, D28): the tint (split at the now line while in progress), the 3 pt stripe (4 pt with
/// Increase Contrast), the tentative hatch, the status and selection outlines, and the text and glyphs exactly where
/// `EventBlockText` placed them, so a glyph is never drawn over text. The tooltip and VoiceOver label hold
/// everything.
public struct EventBlockView: View {
    let content: EventBlockContent
    let state: EventBlockState
    let swatch: CalendarSwatch
    let size: CGSize
    let titleSize: CGFloat
    let increaseContrast: Bool
    let textSpan: ClosedRange<CGFloat>

    @Environment(\.colorScheme) private var colorScheme

    /// `textSpan` is the part of the block that holds the text, from its leading edge: the days in view of an all-day
    /// bar that goes on past them. Nil is the whole block.
    public init(
        content: EventBlockContent, state: EventBlockState, swatch: CalendarSwatch, size: CGSize, titleSize: CGFloat,
        increaseContrast: Bool, textSpan: ClosedRange<CGFloat>? = nil
    ) {
        self.content = content
        self.state = state
        self.swatch = swatch
        let width = max(0, size.width)
        self.size = CGSize(width: width, height: size.height)
        self.titleSize = titleSize
        self.increaseContrast = increaseContrast
        self.textSpan = textSpan ?? 0...width
    }

    private var appearance: BlockAppearance {
        switch (colorScheme == .dark, increaseContrast) {
        case (false, false): .light
        case (true, false): .dark
        case (false, true): .lightIncreasedContrast
        case (true, true): .darkIncreasedContrast
        }
    }

    public var body: some View {
        let isDark = colorScheme == .dark
        let rendering = state.rendering(color: swatch.rgb(dark: isDark), appearance: appearance)
        var shown = content
        shown.caption = rendering.caption ?? rendering.timeLeft
        let text = EventBlockText(
            content: shown, size: CGSize(width: textSpan.upperBound - textSpan.lowerBound, height: size.height),
            measure: EventBlockFontMeasure(titleSize: titleSize))
        let radius = HaloTokens.Radius.md
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            fill(rendering)
            if rendering.hasHatch { Hatch().stroke(swatch.rgb(dark: isDark).color.opacity(0.35), lineWidth: 1) }
            Rectangle()
                .fill(swatch.rgb(dark: isDark).color)
                .frame(width: increaseContrast ? 4 : 3)
            ForEach(Array(text.lines.enumerated()), id: \.offset) { _, line in
                lineView(line, rendering: rendering)
            }
            ForEach(Array(text.glyphs.enumerated()), id: \.offset) { _, placement in
                Image(systemName: placement.glyph.symbol)
                    .font(EventBlockTextRole.time.font(titleSize: titleSize))
                    .foregroundStyle(rendering.secondary.color)
                    .frame(width: placement.rect.width, height: placement.rect.height)
                    .offset(x: textSpan.lowerBound + placement.rect.minX, y: placement.rect.minY)
                    .accessibilityHidden(true)
            }
            if rendering.hasReplyDot {
                Circle()
                    .stroke(HaloTokens.Color.ink.color, lineWidth: 1)
                    .frame(width: 6, height: 6)
                    .offset(x: size.width - 10, y: 4)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(shape)
        .overlay(statusOutline(rendering, shape: shape))
        .overlay(
            shape.strokeBorder(
                rendering.selection.token?.color ?? (increaseContrast ? HaloTokens.Color.border.color : .clear),
                lineWidth: rendering.selection == .none ? (increaseContrast ? 1 : 0) : rendering.selection.width)
        )
        .help(text.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.accessibilityLabel)
    }

    @ViewBuilder private func fill(_ rendering: EventBlockRendering) -> some View {
        if let split = rendering.split, rendering.beforeNowTint != nil {
            VStack(spacing: 0) {
                (rendering.fill(at: 0)?.color ?? .clear).frame(height: size.height * split)
                (rendering.fill(at: 1)?.color ?? .clear)
            }
        } else {
            rendering.fill(at: 0)?.color ?? Color.clear
        }
    }

    @ViewBuilder private func statusOutline(_ rendering: EventBlockRendering, shape: RoundedRectangle) -> some View {
        let isDark = colorScheme == .dark
        switch rendering.statusOutline {
        case .none: EmptyView()
        case .solid: shape.strokeBorder(swatch.rgb(dark: isDark).color, lineWidth: 1)
        case .dashed:
            shape.strokeBorder(swatch.rgb(dark: isDark).color, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
    }

    private func lineView(_ line: EventBlockText.Line, rendering: EventBlockRendering) -> some View {
        let role: EventBlockTextRole =
            switch line.kind {
            case .title: .title
            case .time, .caption: .time
            case .location: .location
            }
        return Text(line.text)
            .font(role.font(titleSize: titleSize))
            .strikethrough(line.kind == .title && rendering.isTitleStruck)
            .foregroundStyle(line.kind == .title ? rendering.title.color : rendering.secondary.color)
            .lineLimit(1)
            .fixedSize()
            .offset(x: textSpan.lowerBound + line.rect.minX, y: line.rect.minY)
    }
}

/// The tentative 45 degree hatch.
private struct Hatch: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = -rect.height
        while x < rect.width {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 6
        }
        return path
    }
}

/// The ground of a dense cluster's list block (D28, issue #201): `sunken` with a 1 pt `border` outline. Its rows and
/// its "+N more" row are drawn over it.
public struct CalendarListBlockGround: View {
    let size: CGSize

    public init(size: CGSize) {
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        shape.fill(HaloTokens.Color.sunken.color)
            .overlay(shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1))
            .frame(width: size.width, height: size.height)
            .accessibilityHidden(true)
    }
}

/// A list row's text for its width (issue #201, D28): the start time only when the row is at least
/// `timeMinimumWidth` wide, and the title cut at a word with an ellipsis only when it does not fit whole.
public struct CalendarListRowText: Equatable, Sendable {
    /// Below this width the row shows the title only; the time stays in the tooltip and the VoiceOver label.
    public static let timeMinimumWidth: CGFloat = 110
    /// The row's horizontal padding on each side and the space between its parts.
    static let padding: CGFloat = 3
    static let spacing: CGFloat = 4

    public let showsTime: Bool
    public let title: String

    /// `stripe` is the calendar stripe's width. The title is measured as caption 11 (`location` at 12 pt), the time
    /// as Martian Mono 11 (`time`).
    public init(
        title: String, time: String, width: CGFloat, stripe: CGFloat,
        measure: some EventBlockTextMeasuring = EventBlockFontMeasure()
    ) {
        showsTime = width >= Self.timeMinimumWidth && !time.isEmpty
        var available = width - 2 * Self.padding - stripe - Self.spacing
        if showsTime { available -= measure.width(of: time, role: .time) + Self.spacing }
        self.title = EventBlockText.cut(Substring(title), width: max(0, available), role: .location, measure: measure)
    }
}

/// One listed event in a list block (issue #201): the calendar's 3 pt stripe (4 pt with Increase Contrast), the
/// start time in mono meta when there is room, then the title in caption, cut at a word only when it must
/// (`CalendarListRowText`). Hover fills `sidebarSelection`; a selected row fills `selection` with the block's 2 pt
/// selection outline, `graphite` while the grid is focused and `border` otherwise. The tooltip holds the time and the
/// whole title.
public struct CalendarListRowView: View {

    let title: String
    let time: String
    let swatch: CalendarSwatch
    let size: CGSize
    let isSelected: Bool
    let isFocused: Bool
    let increaseContrast: Bool
    /// The grid's pointer hover, when the row does not track the pointer itself. Nil uses the row's own hover.
    let pointerHover: Bool?

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    public init(
        title: String, time: String, swatch: CalendarSwatch, size: CGSize, isSelected: Bool, isFocused: Bool,
        increaseContrast: Bool, pointerHover: Bool? = nil
    ) {
        self.title = title
        self.time = time
        self.swatch = swatch
        self.size = size
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.increaseContrast = increaseContrast
        self.pointerHover = pointerHover
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous)
        let hovering = pointerHover ?? hovered
        let fill: Color =
            isSelected
            ? HaloTokens.Color.selection.color : (hovering ? HaloTokens.Color.sidebarSelection.color : .clear)
        let stripe: CGFloat = increaseContrast ? 4 : 3
        let text = CalendarListRowText(title: title, time: time, width: size.width, stripe: stripe)
        HStack(spacing: CalendarListRowText.spacing) {
            Rectangle()
                .fill(swatch.rgb(dark: colorScheme == .dark).color)
                .frame(width: stripe, height: max(0, size.height - 4))
            if text.showsTime {
                Text(time)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(text.title)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, CalendarListRowText.padding)
        .clipped()
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background(fill, in: shape)
        .overlay {
            if isSelected {
                shape.strokeBorder(
                    (isFocused ? HaloTokens.Color.graphite : HaloTokens.Color.border).color, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .help("\(time) \(title)")
        .onHover { hovering in
            guard pointerHover == nil else { return }
            withAnimation(.easeOut(duration: hovering ? 0.12 : 0.16)) { hovered = hovering }
        }
    }
}

/// A list block's "+N more" (D28, issue #201): the label in callout ink-2 wrapping "+2" over "more" when it must,
/// the hover fill step and a 2 pt `graphite` outline while focused. As a row it sits on the block's ground. The label
/// keeps clear of the now line's rule (`TimeGridMore.labelFrame`).
public struct CalendarMoreBlockView: View {
    let label: String
    let size: CGSize
    let isFocused: Bool
    let nowMark: ClosedRange<CGFloat>?

    @State private var hovered = false

    /// `nowMark` is what the now line covers (`NowLine.mark`), measured from the label's top.
    public init(label: String, size: CGSize, isFocused: Bool, nowMark: ClosedRange<CGFloat>? = nil) {
        self.label = label
        self.size = size
        self.isFocused = isFocused
        self.nowMark = nowMark
    }

    /// The part of a block `height` tall the label is centered in: the larger part `nowMark` leaves free, or the
    /// whole block when neither has room for a line.
    static func labelSpan(height: CGFloat, nowMark: ClosedRange<CGFloat>?) -> Range<CGFloat> {
        let whole = 0..<max(0, height)
        guard let nowMark, nowMark.upperBound > 0, nowMark.lowerBound < height else { return whole }
        let above = 0..<max(0, nowMark.lowerBound)
        let below = min(height, nowMark.upperBound)..<height
        let larger = above.upperBound >= below.upperBound - below.lowerBound ? above : below
        let line = HaloTokens.Typography.callout.lineHeight
        return larger.upperBound - larger.lowerBound >= line ? larger : whole
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        let span = Self.labelSpan(height: size.height, nowMark: nowMark)
        Text(label)
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, HaloTokens.Spacing.xs)
            .frame(width: size.width, height: span.upperBound - span.lowerBound)
            .padding(.top, span.lowerBound)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(hovered ? HaloTokens.Color.sidebarSelection.color : .clear, in: shape)
            .overlay {
                if isFocused { shape.strokeBorder(HaloTokens.Color.graphite.color, lineWidth: 2) }
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: hovering ? 0.12 : 0.16)) { hovered = hovering }
            }
    }
}

/// A day column's ground and rules (CD 2.2, U3): `sunken` outside the day start and end, `surface` for today inside
/// them, `ground` otherwise, hour rules in `rule` and half-hour rules in `rule` at 50 percent, drawn as one canvas.
public struct DayColumnGroundView: View {
    let isToday: Bool
    let dayStart: Int
    let dayEnd: Int
    let hourHeight: CGFloat

    public init(isToday: Bool, dayStart: Int, dayEnd: Int, hourHeight: CGFloat) {
        self.isToday = isToday
        self.dayStart = dayStart
        self.dayEnd = dayEnd
        self.hourHeight = hourHeight
    }

    public var body: some View {
        let bands = CalendarColumnGround.bands(isToday: isToday, dayStart: dayStart, dayEnd: dayEnd)
        let rule = HaloTokens.Color.rule.color
        Canvas { context, size in
            for band in bands {
                let rect = CGRect(
                    x: 0, y: CGFloat(band.minutes.lowerBound) / 60 * hourHeight, width: size.width,
                    height: CGFloat(band.minutes.count) / 60 * hourHeight)
                context.fill(Path(rect), with: .color(band.token.color))
            }
            for hour in 0..<24 {
                let y = CGFloat(hour) * hourHeight
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(rule))
                context.fill(
                    Path(CGRect(x: 0, y: y + hourHeight / 2, width: size.width, height: 1)),
                    with: .color(rule.opacity(0.5)))
            }
            // The column's leading edge.
            context.fill(Path(CGRect(x: 0, y: 0, width: 1, height: size.height)), with: .color(rule))
        }
        .accessibilityHidden(true)
    }
}

/// The 56 pt time gutter (D4): hour labels in Martian Mono 11 ink-3 in the Mac's hour cycle, the hour the now pill
/// covers left out.
public struct TimeGutterView: View {
    public static let width: CGFloat = 56
    nonisolated static let labelHours = 1..<24

    nonisolated static func labelTop(hour: Int, hourHeight: CGFloat) -> CGFloat {
        CGFloat(hour) * hourHeight - 7
    }

    let hourHeight: CGFloat
    let calendar: Calendar
    let hiddenHours: Set<Int>

    public init(hourHeight: CGFloat, calendar: Calendar, hiddenHours: Set<Int>) {
        self.hourHeight = hourHeight
        self.calendar = calendar
        self.hiddenHours = hiddenHours
    }

    public var body: some View {
        let day = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        ZStack(alignment: .topTrailing) {
            ForEach(Self.labelHours, id: \.self) { hour in
                if !hiddenHours.contains(hour), let date = calendar.date(byAdding: .hour, value: hour, to: day) {
                    Text(CalendarTimeText.time(date, calendar: calendar))
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle(HaloTokens.Color.ink3.color)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.trailing, HaloTokens.Spacing.sm)
                        .offset(y: Self.labelTop(hour: hour, hourHeight: hourHeight))
                }
            }
        }
        .frame(width: Self.width, height: hourHeight * 24, alignment: .topTrailing)
        .accessibilityHidden(true)
    }
}

/// One Month pill (D4, D28): a timed event is the calendar's dot, the title over up to two lines and the start time
/// when it fits; an all-day or multi-day event is a tinted bar with the stripe. Hover steps the fill; selection draws
/// the outline.
public struct MonthPillView<Key: Hashable & Sendable>: View {
    let pill: MonthPill<Key>
    let swatch: CalendarSwatch
    let width: CGFloat
    let isSelected: Bool
    let isFocused: Bool
    let isPast: Bool
    let pointerHover: Bool?

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    public init(
        pill: MonthPill<Key>, swatch: CalendarSwatch, width: CGFloat, isSelected: Bool, isFocused: Bool, isPast: Bool,
        pointerHover: Bool? = nil
    ) {
        self.pill = pill
        self.swatch = swatch
        self.width = width
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.isPast = isPast
        self.pointerHover = pointerHover
    }

    public var body: some View {
        let isHovered = pointerHover ?? hovered
        let isDark = colorScheme == .dark
        let rgb = swatch.rgb(dark: isDark)
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous)
        let style = EventBlockStyle(
            color: rgb, appearance: isDark ? .dark : .light,
            level: isPast ? (isSelected ? .pastSelected : .past) : (isSelected ? .selected : .normal))
        HStack(alignment: .firstTextBaseline, spacing: MonthLayout<Key>.horizontalPadding) {
            if !pill.isBar {
                // Centered on the lowercase letters, not standing on the baseline.
                Circle().fill(rgb.color).frame(width: MonthLayout<Key>.dotWidth, height: MonthLayout<Key>.dotWidth)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(pill.titleLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle((isPast ? HaloTokens.Color.ink2 : HaloTokens.Color.ink).color)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let time = pill.time {
                Text(time)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.leading, MonthLayout<Key>.horizontalPadding + (pill.isBar ? MonthLayout<Key>.stripeWidth : 0))
        .padding(.trailing, MonthLayout<Key>.horizontalPadding)
        .padding(.vertical, MonthLayout<Key>.pillPadding)
        .frame(width: width, height: pill.height, alignment: .leading)
        .background {
            if pill.isBar {
                (isHovered ? style.hoverFill : style.fill).color
                    .overlay(alignment: .leading) { rgb.color.frame(width: MonthLayout<Key>.stripeWidth) }
                    .clipShape(shape)
            } else if isHovered || isSelected {
                (isSelected ? HaloTokens.Color.selection : HaloTokens.Color.sunken).color.clipShape(shape)
            }
        }
        .overlay {
            if isSelected {
                shape.strokeBorder(
                    (isFocused ? HaloTokens.Color.graphite : HaloTokens.Color.border).color, lineWidth: 2)
            }
        }
        .contentShape(shape)
        .onHover { hovering in
            guard pointerHover == nil else { return }
            withAnimation(.easeOut(duration: hovering ? 0.12 : 0.16)) { hovered = hovering }
        }
    }
}
