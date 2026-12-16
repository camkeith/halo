import Foundation

/// An event's own status as a block draws it (D5).
public enum EventBlockStatus: Sendable, Hashable, CaseIterable {
    case confirmed, declined, tentative, needsReply, canceled
}

/// What a block is showing right now. Hover, selection and in progress each own one channel (D5, review U2): hover
/// the fill step, selection the outline plus one tint step, in progress the tint split at now plus the time left.
public struct EventBlockState: Sendable, Hashable {
    public var isHovered = false
    public var isSelected = false
    /// The grid has keyboard focus, or the block's popover is open (D12: the anchor reads as focused selected).
    public var isFocused = false
    /// Ended before now.
    public var isPast = false
    /// While in progress, how far through it now is, 0 to 1, and the minutes left.
    public var progress: Double?
    public var minutesLeft: Int?
    public var status = EventBlockStatus.confirmed

    public init(
        isHovered: Bool = false, isSelected: Bool = false, isFocused: Bool = false, isPast: Bool = false,
        progress: Double? = nil, minutesLeft: Int? = nil, status: EventBlockStatus = .confirmed
    ) {
        self.isHovered = isHovered
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.isPast = isPast
        self.progress = progress
        self.minutesLeft = minutesLeft
        self.status = status
    }

    public var isInProgress: Bool { progress != nil }

    /// Resolves the state for one calendar color and appearance.
    public func rendering(color: BlockRGB, appearance: BlockAppearance) -> EventBlockRendering {
        let declined = status == .declined
        let level: BlockTintLevel =
            switch (isPast, isSelected) {
            case (true, true): .pastSelected
            case (true, false): .past
            case (false, true): .selected
            case (false, false): .normal
            }
        let tint = declined ? nil : EventBlockStyle(color: color, appearance: appearance, level: level)
        // In progress: the part before now at the past tint, the rest at the full tint.
        let beforeNow =
            declined || !isInProgress
            ? nil : EventBlockStyle(color: color, appearance: appearance, level: isSelected ? .pastSelected : .past)
        let selection: EventBlockRendering.SelectionOutline =
            !isSelected ? .none : isFocused ? .focused : .unfocused
        let statusOutline: EventBlockRendering.StatusOutline =
            switch status {
            case .declined: .solid
            case .needsReply: .dashed
            default: .none
            }
        return EventBlockRendering(
            tint: tint, beforeNowTint: beforeNow, split: declined ? nil : progress.map { min(1, max(0, $0)) },
            isHovered: isHovered, selection: selection, statusOutline: statusOutline,
            title: isPast || declined ? HaloTokens.Color.ink2 : HaloTokens.Color.ink,
            secondary: HaloTokens.Color.ink2, isTitleStruck: declined || status == .canceled,
            hasHatch: status == .tentative, hasReplyDot: status == .needsReply,
            caption: status == .canceled ? "Canceled" : nil,
            timeLeft: isInProgress ? minutesLeft.map { "\($0) min left" } : nil)
    }
}

/// A block's resolved drawing: which fills, outlines, marks and lines it has. Nothing here is ever a gold token.
public struct EventBlockRendering: Equatable, Sendable {
    public enum SelectionOutline: Sendable, Equatable {
        /// No selection.
        case none
        /// 2 pt `graphite`.
        case focused
        /// 2 pt `border`, while the grid is not focused.
        case unfocused

        public var token: ColorToken? {
            switch self {
            case .none: nil
            case .focused: HaloTokens.Color.graphite
            case .unfocused: HaloTokens.Color.border
            }
        }

        public var width: CGFloat { self == .none ? 0 : 2 }
    }

    /// A 1 pt outline in the calendar's color: solid for a shown declined event, dashed for one that needs a reply.
    public enum StatusOutline: Sendable, Equatable { case none, solid, dashed }

    /// Nil for a declined event, which is outline only.
    public var tint: EventBlockStyle?
    /// While in progress, the tint above the now line.
    public var beforeNowTint: EventBlockStyle?
    /// Where the now line splits the block, 0 to 1 from its top.
    public var split: Double?
    public var isHovered: Bool
    public var selection: SelectionOutline
    public var statusOutline: StatusOutline
    public var title: ColorToken
    public var secondary: ColorToken
    public var isTitleStruck: Bool
    /// The tentative 45 degree hatch.
    public var hasHatch: Bool
    /// The 6 pt ink dot of an invitation that needs a reply.
    public var hasReplyDot: Bool
    public var caption: String?
    /// "18 min left" while in progress.
    public var timeLeft: String?

    /// The fill at a point `fraction` of the way down the block, with the hover step when hovered.
    public func fill(at fraction: Double) -> BlockRGB? {
        let style = (split.map { fraction < $0 } ?? false) ? beforeNowTint : tint
        return isHovered ? style?.hoverFill : style?.fill
    }

    /// Every token the rendering uses.
    public var tokens: [ColorToken] { [title, secondary] + [selection.token].compactMap { $0 } }
}

/// A day column's ground for a minute of the day (CD 2.2, U3): `sunken` outside Halo's day start and end, `surface`
/// for today inside them, `ground` otherwise. Weekends are not dimmed.
public enum CalendarColumnGround {
    public static func token(isToday: Bool, minute: Int, dayStart: Int, dayEnd: Int) -> ColorToken {
        guard minute >= dayStart, minute < dayEnd else { return HaloTokens.Color.sunken }
        return isToday ? HaloTokens.Color.surface : HaloTokens.Color.ground
    }

    /// A column's grounds as minute ranges, top to bottom.
    public static func bands(isToday: Bool, dayStart: Int, dayEnd: Int) -> [(minutes: Range<Int>, token: ColorToken)] {
        let start = min(max(0, dayStart), 1440)
        let end = min(max(start, dayEnd), 1440)
        let inside = token(isToday: isToday, minute: start, dayStart: start, dayEnd: end)
        return [(0..<start, HaloTokens.Color.sunken), (start..<end, inside), (end..<1440, HaloTokens.Color.sunken)]
            .filter { !$0.0.isEmpty }
    }
}
