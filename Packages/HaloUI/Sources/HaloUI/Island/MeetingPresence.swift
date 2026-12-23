import Foundation

/// A meeting as the notch reads it (add-notch-meetings D4): the meeting coordinator's activity, its timer in whole
/// seconds and the call it offers to record. The App's live link builds it from `MeetingCoordinator` once a second and
/// hands it to the renderer, which redraws only for what it shows (D4). Pure.
public struct MeetingPresence: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case recording
        case paused
    }

    /// Nil while no meeting is open; a meeting being processed after Stop counts as closed, as on the bar.
    public var phase: Phase?
    public var elapsedSeconds: Int
    /// A call Halo offers to record (the app's name), nil without one.
    public var offerAppName: String?
    /// The offered call's process, so Record Zoom call records that call and no other (add-notch-meetings D9).
    public var offerPID: Int32?
    /// The live captions card is switched on (add-notch-meetings D13), for the meeting dial's control.
    public var captionsOn: Bool

    public init(
        phase: Phase? = nil, elapsedSeconds: Int = 0, offerAppName: String? = nil, offerPID: Int32? = nil,
        captionsOn: Bool = false
    ) {
        self.phase = phase
        self.elapsedSeconds = elapsedSeconds
        self.offerAppName = offerAppName
        self.offerPID = offerPID
        self.captionsOn = captionsOn
    }

    public var isOpen: Bool { phase != nil }

    /// The whole minutes recorded, the only part of the time VoiceOver reads (D15).
    public var wholeMinutes: Int { max(0, elapsedSeconds) / 60 }

    /// The bar's state for the same meeting, so the notch takes its labels and its dot's color from
    /// `MeetingBarState` and the two surfaces cannot disagree.
    public func barState(level: Double) -> MeetingBarState? {
        switch phase {
        case .recording?: .recording(elapsed: TimeInterval(max(0, elapsedSeconds)), level: level)
        case .paused?: .paused(elapsed: TimeInterval(max(0, elapsedSeconds)))
        case nil: nil
        }
    }

    /// The wing timer, `h:mm:ss` as on the bar.
    public var timerText: String { TimerFormat.meeting(elapsedSeconds) }

    /// The island's VoiceOver value for a meeting (D15): "Recording meeting, 12 minutes", "Recording meeting,
    /// 1 minute", "Recording meeting" in the first minute, or "Meeting paused". Minutes only, so the value changes at
    /// most once a minute. Nil while no meeting is open.
    public var accessibilityValue: String? {
        guard let state = barState(level: 0) else { return nil }
        guard phase == .recording else { return state.accessibilityLabel }
        switch wholeMinutes {
        case 0: return state.accessibilityLabel
        case 1: return "\(state.accessibilityLabel), 1 minute"
        case let minutes: return "\(state.accessibilityLabel), \(minutes) minutes"
        }
    }

    /// True when `self` needs a redraw that `old` did not, for a notch that draws no timer: the phase, the offer or
    /// the whole minute changed (D4). A shape that shows the timer redraws on every second instead, and so does the
    /// dial, the only place that shows `captionsOn`.
    public func changesUntimedForm(from old: MeetingPresence) -> Bool {
        phase != old.phase || offerAppName != old.offerAppName || offerPID != old.offerPID
            || wholeMinutes != old.wholeMinutes
    }
}

/// Holds Halo's surface while a meeting is open (add-notch-meetings D7). "Show Halo in: Automatic" follows the
/// pointer's display, and the live link chooses the surface again at every state boundary; a meeting would then jump
/// between the notch and the bar for an hour. While a meeting is open the surface may be chosen again only when the
/// meeting starts, pauses, resumes or stops, a dictation starts or ends, "Show Halo in" changes, or the notch becomes
/// available or unavailable. The live link chooses at a dictation's start on the hotkey path, without asking this
/// value, and does not choose again while the dictation captures. With no meeting open every call allows a choice, as
/// before. Pure.
public struct MeetingSurfaceHold: Sendable, Equatable {
    private var phase: MeetingPresence.Phase?
    private var preference: HaloSurfacePreference?
    private var available: Bool?

    public init() {}

    /// Whether the surface may be chosen again now. `available` is whether the notched built-in display can show
    /// Halo (lid open, not mirroring); `dictationBoundary` is true when a dictation started or ended since the last
    /// call. The live link calls only while no dictation captures, so from there it marks an end; the hotkey path has
    /// already chosen at the start. Every call records the facts it was given, so the next call compares with them.
    public mutating func mayChoose(
        phase: MeetingPresence.Phase?, preference: HaloSurfacePreference, available: Bool, dictationBoundary: Bool
    ) -> Bool {
        defer {
            self.phase = phase
            self.preference = preference
            self.available = available
        }
        guard phase != nil else { return true }
        return phase != self.phase || preference != self.preference || available != self.available
            || dictationBoundary
    }
}
