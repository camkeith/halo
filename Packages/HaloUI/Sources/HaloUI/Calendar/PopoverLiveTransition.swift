import Foundation

/// The event popover's time-dependent parts for one `now` (add-calendar-views D33). The presenter evaluates it on every
/// minute tick, so the caption, Join's prominence and the call line change at the minute they belong to. Pure.
public struct PopoverLiveTransition: Equatable, Sendable {
    /// Where the event is in time. Each boundary is one transition: one crossfade and at most one height change.
    public enum Phase: Equatable, Sendable {
        /// More than 10 minutes before the start.
        case upcoming
        /// Within 10 minutes of the start (D13: the caption and Join's primary window open together).
        case startingSoon
        case inProgress
        case ended
    }

    /// How Join is drawn (D13 row 12).
    public enum Join: Equatable, Sendable {
        case hidden
        /// A plain button, more than 10 minutes before the start.
        case plain
        /// The prominent primary action (Return), from 10 minutes before the start until the end.
        case primary
    }

    /// Minutes before the start when the caption appears and Join becomes primary.
    public static let startingSoonMinutes = 10

    public let phase: Phase
    /// "Starts in 6 min" or "In progress · 18 min left"; nil otherwise.
    public let caption: String?
    public let join: Join
    /// The "Video call · Zoom" line and its Copy Link, shown whenever a call link exists and the event has not ended.
    public let showsCallLine: Bool
    /// Before the start only; the router and D8's other conditions decide the rest.
    public let allowsRecordSwitch: Bool
    /// "Halo is recording this event" with the dot in its well, from the start while a linked recording is live.
    public let showsLiveRecording: Bool

    /// `hasCallLink` is whether the occurrence has a call link (`CallLinkHost`); `isCanceled` and `isAllDay` remove
    /// Join, the call line and the Record switch (D13); `recordingLive` is whether the router reports a linked live
    /// recording.
    public init(
        start: Date, end: Date, now: Date, isAllDay: Bool = false, isCanceled: Bool = false,
        hasCallLink: Bool = false, recordingLive: Bool = false
    ) {
        let phase: Phase
        if now >= end {
            phase = .ended
        } else if now >= start {
            phase = .inProgress
        } else if start.timeIntervalSince(now) <= TimeInterval(Self.startingSoonMinutes * 60) {
            phase = .startingSoon
        } else {
            phase = .upcoming
        }
        self.phase = phase
        let timed = !isAllDay
        let callable = timed && !isCanceled && hasCallLink
        switch phase {
        case .startingSoon where timed && !isCanceled:
            caption = "Starts in \(Self.minutes(from: now, to: start)) min"
        case .inProgress where timed && !isCanceled:
            caption = "In progress · \(Self.minutes(from: now, to: end)) min left"
        default:
            caption = nil
        }
        switch phase {
        case .ended: join = .hidden
        case _ where !callable: join = .hidden
        case .upcoming: join = .plain
        case .startingSoon, .inProgress: join = .primary
        }
        showsCallLine = callable && phase != .ended
        allowsRecordSwitch = timed && !isCanceled && (phase == .upcoming || phase == .startingSoon)
        showsLiveRecording = recordingLive && phase == .inProgress
    }

    /// The whole minutes from `from` to `to`, rounded up, never below 1 ("Starts in 1 min" in the last minute).
    static func minutes(from: Date, to: Date) -> Int {
        max(1, Int((to.timeIntervalSince(from) / 60).rounded(.up)))
    }

    /// What decides the popover's height: the rows that are present, not the numbers inside them. Two values with the
    /// same layout draw at the same height, so a minute tick never resizes the popover.
    public struct Layout: Equatable, Sendable {
        public let hasCaption: Bool
        public let join: Join
        public let showsCallLine: Bool
        public let allowsRecordSwitch: Bool
        public let showsLiveRecording: Bool
    }

    public var layout: Layout {
        Layout(
            hasCaption: caption != nil, join: join, showsCallLine: showsCallLine,
            allowsRecordSwitch: allowsRecordSwitch, showsLiveRecording: showsLiveRecording)
    }

    /// True when going from `previous` to this value changes the height (D12: at most once per transition).
    public func changesHeight(from previous: PopoverLiveTransition) -> Bool {
        previous.layout != layout
    }

    /// What VoiceOver hears when time crosses a boundary while the popover is open (D33): "Starts now" at the start,
    /// "Ended" at the end, nothing for a minute tick.
    public func announcement(from previous: PopoverLiveTransition) -> String? {
        guard previous.phase != phase else { return nil }
        switch phase {
        case .inProgress where previous.phase == .upcoming || previous.phase == .startingSoon: return "Starts now"
        case .ended: return "Ended"
        default: return nil
        }
    }
}
