import SwiftUI

/// Token colors for the picker, resolved to their High Contrast values when the picker's Increase Contrast input is
/// on (add-date-picker D13). Nothing here is gold.
struct PickerColors {
    let highContrast: Bool

    func callAsFunction(_ token: ColorToken) -> Color { token.color(highContrast: highContrast) }
}

extension View {
    /// The quiet hover fade (D12, QUIET MOTION): in over 110 ms, out over 160 ms, instant under Reduce Motion.
    func quietHoverAnimation(_ hovered: Bool, reduceMotion: Bool) -> some View {
        animation(DatePickerMotion.hover(reduceMotion: reduceMotion)?.animation(hovering: hovered), value: hovered)
    }
}

/// The picker's small buttons: chips, the month arrows and the time steps (D8, D9, D10). A quiet `sunken` hover,
/// graphite with on-graphite text when selected. A chip is outlined in `rule`; under Increase Contrast the outline,
/// and a stroke around any fill, is `border`, so a fill is never the only boundary.
struct PickerButtonStyle: ButtonStyle {
    var isSelected = false
    /// Hover owned by the caller's state (chips, so fixtures can show it); nil tracks the pointer locally.
    var isHovered: Bool?
    var onHover: (@MainActor (Bool) -> Void)?
    var foreground: ColorToken = HaloTokens.Color.ink
    var outlined = false
    var horizontalPadding: CGFloat = HaloTokens.Spacing.sm
    var height: CGFloat
    var highContrast: Bool
    var reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        PickerButtonBody(style: self, label: configuration.label, pressed: configuration.isPressed)
    }
}

private struct PickerButtonBody<Label: View>: View {
    let style: PickerButtonStyle
    let label: Label
    let pressed: Bool

    @Environment(\.isEnabled) private var isEnabled
    @State private var pointerInside = false

    var body: some View {
        let colors = PickerColors(highContrast: style.highContrast)
        let hovered = isEnabled && (style.isHovered ?? pointerInside)
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous)
        let fill: ColorToken? =
            style.isSelected
            ? HaloTokens.Color.graphite
            : pressed ? HaloTokens.Color.controlPressed : hovered ? HaloTokens.Color.sunken : nil
        label
            .foregroundStyle(colors(style.isSelected ? HaloTokens.Color.onGraphite : style.foreground))
            .padding(.horizontal, style.horizontalPadding)
            .frame(minHeight: style.height)
            .background(fill.map { AnyShapeStyle(colors($0)) } ?? AnyShapeStyle(.clear), in: shape)
            .overlay {
                if style.outlined || (style.highContrast && fill != nil) {
                    shape.strokeBorder(
                        colors(style.highContrast ? HaloTokens.Color.border : HaloTokens.Color.rule), lineWidth: 1)
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.5)
            .onHover { inside in
                pointerInside = inside
                style.onHover?(inside)
            }
            .quietHoverAnimation(hovered, reduceMotion: style.reduceMotion)
    }
}

/// Chips in rows that wrap at the content width, never cut (D10, NO TRUNCATION).
struct ChipFlow: Layout {
    var spacing: CGFloat = HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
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

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let next = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if !row.indices.isEmpty && next > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

/// The accessibility identifiers of the picker's parts, for UI tests and the Tab order check (D7); VoiceOver reads
/// the labels, never these.
public enum DatePickerIdentifier {
    public static let typedLine = "date-picker-typed-line"
    public static let grid = "date-picker-grid"
    public static let time = "date-picker-time"
    public static let previousMonth = "date-picker-previous-month"
    public static let nextMonth = "date-picker-next-month"
    public static let removeDate = "date-picker-remove-date"
    public static let cancel = "date-picker-cancel"
    public static let apply = "date-picker-apply"

    public static func chip(_ chip: DatePickerState.Chip) -> String {
        "date-picker-chip-" + chip.title.lowercased().replacingOccurrences(of: " ", with: "-")
    }
}
