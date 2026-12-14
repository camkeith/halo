import CoreGraphics
import Foundation

/// Timings for the floating bar. Listening loudness is already smoothed by capture
/// (`liveAttack` 15 ms, `liveRelease` 120 ms). These constants are the bar's own motion.
public enum FloatingBarMotion {
    /// Writing's gold streak waits this long, so a fast result never flashes.
    public static let writingDelay: TimeInterval = 0.15
    /// One figure-eight loop of the writing streak.
    public static let streakLoop: TimeInterval = 1.4
    /// Ready turns the hourglass halfway, once.
    public static let readyTurn: TimeInterval = 0.24
    /// Half a turn, in radians.
    public static let readyTurnRadians: CGFloat = .pi
    /// Paused eases the frozen meter to ink-3.
    public static let pausedSettle: TimeInterval = 0.18
    /// Reduce Motion opacity, and the bar's show and hide when motion is reduced.
    public static let reduceMotion: TimeInterval = 0.12
    /// The undrawn ribbon while listening.
    public static let ghostOpacity: CGFloat = 0.25
    /// Silence. 0 dBFS fills the ribbon; louder values stay full.
    public static let loudnessFloorDBFS: Double = -60
    /// Capture writes this when it stops or pauses. It is not a loudness sample, and the ribbon does not follow it.
    public static let stoppedLevelDBFS: Double = -100
    /// The lower lobe is the bottom half of the ribbon. Ready fills that far.
    public static let lowerLobeFraction: CGFloat = 0.5
    /// Head, middle and tail of the writing streak, in points on the 18 pt ribbon.
    /// The head is wider than the ribbon, so the mask shows a full segment; the tail is narrower.
    public static let streakWidths: (CGFloat, CGFloat, CGFloat) = (2.4, 1.4, 0.7)
    /// Push-to-talk shows the timer only after this long. Labeled modes show it at once.
    public static let pushToTalkTimer: TimeInterval = 5
}

/// What the bar is showing. `labeled` is toggle or hands-free; push-to-talk stays narrow.
public enum FloatingBarKind: Equatable, Sendable {
    case hidden
    case listening(labeled: Bool)
    case writing(labeled: Bool)
    case ready(labeled: Bool)
    case paused(labeled: Bool)
    case notice(FloatingBarNotice)
    /// A meeting records or is paused (add-meeting-capture D15).
    case meeting(MeetingBarState)

    /// The dictation state whose hourglass motion this kind uses: a recording meeting is the Listening fill and a
    /// paused one the Paused freeze, so the glyph and its stills have one source.
    var glyphKind: FloatingBarKind {
        switch self {
        case .meeting(.recording): .listening(labeled: true)
        case .meeting(.paused): .paused(labeled: true)
        default: self
        }
    }
}

/// A notice the bar can show: a dictation failure (`nothingHeard` is not a notice), the launch's recovered
/// dictations (add-dictation-history D4, D13), or what learning and Teach Halo did (add-personalization D17).
public enum FloatingBarNotice: Equatable, Sendable {
    case copiedInstead(appName: String?)
    /// `saved` when the dictation is kept in Dictations (history on and the library open).
    case noTextField(saved: Bool)
    /// Launch recovery transcribed `count` dictations.
    case recovered(count: Int)
    case focusChanged
    case pausedTooLong
    case interrupted
    case secureField
    case pasteboardRejected
    case microphoneUnavailable
    case noSpeechEngine
    case transcriptionFailed
    /// A meeting notice (add-meeting-capture D5, D12, D15), with its own buttons.
    case meeting(MeetingNotice)
    /// Halo learned a spelling, or Teach Halo added a word, with the miss it will replace when there is one (D12,
    /// D13). Undo reverses that change.
    case learned(term: String, alias: String?)
    /// Clipboard text Teach Halo offers to add; nothing is stored until Add (D13 step 2).
    case teachHaloConfirm(text: String)
    case teachHaloNeedsSelection
    case teachHaloNeedsCopy
    case teachHaloTooLong
    /// Teach Halo found the word (and its alias) already in the dictionary: nothing was added.
    case teachHaloKnown(term: String)
    /// The library is locked, so Teach Halo stored nothing.
    case teachHaloLocked
    /// The store refused the word.
    case teachHaloFailed
    /// The dictation's words could not be written to Dictations; `outOfSpace` when the disk is nearly full (QA RES-2).
    /// The words stay available through Paste Last Transcript.
    case notSaved(outOfSpace: Bool)

    public var message: String {
        switch self {
        case .meeting(let notice):
            notice.message
        case .copiedInstead(let appName):
            if let appName, !appName.isEmpty {
                "Couldn't type into \(appName). Copied instead."
            } else {
                "Copied. Press \u{2318}V to paste."
            }
        case .noTextField(let saved):
            saved ? "No text field. Saved to Dictations." : "No text field. Copied instead."
        case .recovered(let count):
            count == 1 ? "Recovered 1 dictation." : "Recovered \(count) dictations."
        case .focusChanged:
            "Not inserted: you switched apps. Use Paste Last Transcript."
        case .pausedTooLong:
            "Paused too long, so not inserted. Use Paste Last Transcript."
        case .interrupted:
            "Interrupted by sleep. Use Paste Last Transcript."
        case .secureField:
            "Not typed into a password field."
        case .pasteboardRejected:
            "Couldn't write to the clipboard. Use Paste Last Transcript."
        case .microphoneUnavailable:
            "Microphone unavailable."
        case .noSpeechEngine:
            "The speech model isn't ready yet."
        case .transcriptionFailed:
            "Couldn't transcribe that."
        case .learned(let term, let alias):
            if let alias {
                "Halo will write \u{201C}\(term)\u{201D} for \u{201C}\(alias)\u{201D}."
            } else {
                "Added \u{201C}\(term)\u{201D} to your dictionary."
            }
        case .teachHaloConfirm(let text):
            "Add \u{201C}\(text)\u{201D} to your dictionary?"
        case .teachHaloNeedsSelection:
            "Select a word, then use Teach Halo."
        case .teachHaloNeedsCopy:
            "Copy the word, then use Teach Halo."
        case .teachHaloTooLong:
            "Teach Halo works on a word or a name, up to three words."
        case .teachHaloKnown(let term):
            "\u{201C}\(term)\u{201D} is already in your dictionary."
        case .teachHaloLocked:
            "Halo's library is locked, so it can't add words right now."
        case .teachHaloFailed:
            "Couldn't add that word to your dictionary."
        case .notSaved(let outOfSpace):
            outOfSpace ? "Your Mac is out of space. Not saved to Dictations." : "Couldn't save to Dictations."
        }
    }

    /// A second line, when the message itself does not already say what to do.
    public var detail: String? {
        switch self {
        case .copiedInstead(let appName):
            if let appName, !appName.isEmpty { "Press \u{2318}V to paste." } else { nil }
        case .notSaved: "Use Paste Last Transcript."
        default:
            nil
        }
    }

    /// The notice's one action: "Open" when it leads to Dictations, "Undo" for what Halo learned, "Add" for a
    /// confirmation; nil for the rest. A meeting notice's buttons are its `actions`.
    public var actionTitle: String? {
        switch self {
        case .noTextField(let saved): saved ? "Open" : nil
        case .recovered: "Open"
        case .learned: "Undo"
        case .teachHaloConfirm: "Add"
        default: nil
        }
    }

    /// What the action does, for VoiceOver.
    public var actionHint: String? {
        switch self {
        case .noTextField(saved: true), .recovered: "Opens Dictations"
        case .learned: "Undoes this change to your dictionary"
        case .teachHaloConfirm: "Adds it to your dictionary"
        default: nil
        }
    }

    /// "Cancel" beside a confirmation's action; nil for the rest.
    public var cancelTitle: String? {
        if case .teachHaloConfirm = self { "Cancel" } else { nil }
    }

    public var status: HealthStatus {
        switch self {
        case .meeting(let notice): notice.status
        case .noTextField, .interrupted, .recovered, .learned, .teachHaloConfirm, .teachHaloNeedsSelection,
            .teachHaloNeedsCopy, .teachHaloTooLong, .teachHaloKnown:
            .info
        case .microphoneUnavailable, .noSpeechEngine, .transcriptionFailed, .teachHaloFailed, .notSaved: .problem
        case .copiedInstead, .focusChanged, .pausedTooLong, .secureField, .pasteboardRejected, .teachHaloLocked:
            .attention
        }
    }
}

/// One observation of dictation, plus the clock and the Reduce Motion flag.
public struct FloatingBarInput: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case idle
        case listening(labeled: Bool)
        case paused
        case finalizing
        case inserted
        case failed(FloatingBarNotice)
    }

    public var kind: Kind
    /// Smoothed input level in dBFS.
    public var levelDBFS: Double
    public var reduceMotion: Bool
    public var at: Date

    public init(kind: Kind, levelDBFS: Double, reduceMotion: Bool, at: Date) {
        self.kind = kind
        self.levelDBFS = levelDBFS
        self.reduceMotion = reduceMotion
        self.at = at
    }
}

/// The bar's value state. Views and the panel read this; they do not read dictation.
public struct FloatingBarModel: Equatable, Sendable {
    public var kind: FloatingBarKind
    /// 0 is empty, 1 fills the ribbon to the top. Frozen while paused or finalizing.
    public var fill: CGFloat
    public var showStreak: Bool
    public var reduceMotion: Bool
    public var startedAt: Date?
    public var frozenElapsed: TimeInterval?
    public var finalizingSince: Date?

    public init(
        kind: FloatingBarKind = .hidden,
        fill: CGFloat = 0,
        showStreak: Bool = false,
        reduceMotion: Bool = false,
        startedAt: Date? = nil,
        frozenElapsed: TimeInterval? = nil,
        finalizingSince: Date? = nil
    ) {
        self.kind = kind
        self.fill = fill
        self.showStreak = showStreak
        self.reduceMotion = reduceMotion
        self.startedAt = startedAt
        self.frozenElapsed = frozenElapsed
        self.finalizingSince = finalizingSince
    }

    public static let hidden = FloatingBarModel()

    public var size: CGSize { FloatingBarFrame.size(for: kind) }

    public func elapsed(at date: Date) -> TimeInterval {
        if let frozenElapsed { return max(0, frozenElapsed) }
        guard let startedAt else { return 0 }
        return max(0, date.timeIntervalSince(startedAt))
    }

    /// The dictation timer. A meeting's timer is its own `h:mm:ss` (`MeetingBarState.timerText`).
    public func showsTimer(at date: Date) -> Bool {
        switch kind {
        case .paused:
            return true
        case .listening(let labeled):
            return labeled || elapsed(at: date) >= FloatingBarMotion.pushToTalkTimer
        case .writing, .ready, .notice, .hidden, .meeting:
            return false
        }
    }

    /// Visible label. Push-to-talk listening and writing keep it off the bar; VoiceOver still has one.
    public var visibleLabel: String? {
        switch kind {
        case .listening(let labeled): labeled ? "Listening" : nil
        case .writing(let labeled): labeled ? "Writing" : nil
        case .paused: "Paused"
        case .meeting(let state): state.label
        case .ready, .notice, .hidden: nil
        }
    }

    public var accessibilityLabel: String {
        switch kind {
        case .listening: "Listening"
        case .writing: "Writing"
        case .paused: "Dictation paused"
        case .ready: "Text inserted"
        case .notice(let notice): notice.message
        case .meeting(let state): state.accessibilityLabel
        case .hidden: ""
        }
    }

    public var usesNarrowWidth: Bool {
        switch kind {
        case .listening(false), .writing(false), .ready(false): true
        default: false
        }
    }

    public func showsPause(hovering: Bool) -> Bool {
        switch kind {
        case .listening(let labeled): labeled || hovering
        case .paused: true
        case .writing, .ready, .notice, .hidden, .meeting: false
        }
    }

    public func showsHide(hovering: Bool) -> Bool {
        switch kind {
        case .listening(let labeled), .writing(let labeled), .ready(let labeled):
            labeled || hovering
        case .paused: true
        case .notice, .hidden, .meeting: false
        }
    }

    public var pauseAccessibilityLabel: String {
        switch kind {
        case .paused: "Resume dictation"
        case .meeting(let state): state.pauseAccessibilityLabel
        default: "Pause dictation"
        }
    }

    public var hideAccessibilityLabel: String { "Hide bar" }

    public func timerText(at date: Date) -> String {
        FloatingBarReducer.timerText(elapsed(at: date))
    }
}

/// Hide stays down for the session that requested it, and through that session's result,
/// until a later listening session starts.
public struct FloatingBarHide: Equatable, Sendable {
    public var session: UUID?
    public var untilNextSession = false

    public init() {}

    public mutating func hide(session: UUID?) {
        if let session {
            self.session = session
            untilNextSession = false
        } else {
            self.session = nil
            untilNextSession = true
        }
    }

    /// Call with the session id of the state just observed. Returns whether the bar stays hidden.
    public mutating func note(session: UUID?) -> Bool {
        if untilNextSession {
            if session != nil {
                untilNextSession = false
                return false
            }
            return true
        }
        guard let held = self.session else { return false }
        if let session, session != held {
            self.session = nil
            return false
        }
        return true
    }
}

/// Where the bar sits, and how big each state is (DESIGN.md state table).
public enum FloatingBarFrame {
    public static let barHeight: CGFloat = 36
    public static let narrowWidth: CGFloat = 112
    public static let labeledWidth: CGFloat = 236
    public static let noticeSize = CGSize(width: 320, height: 56)
    /// Meeting notices are wider, so each one's text fits two lines beside its buttons (`MeetingNoticeFitTests`).
    public static let meetingNoticeSize = CGSize(width: 360, height: 56)
    /// Meeting recording and paused (DESIGN.md states table).
    public static let meetingSize = CGSize(width: 300, height: 36)
    public static let edgeMargin = HaloTokens.Spacing.md
    /// Room so the bar's shadow is not clipped by the panel.
    public static let shadowMargin: CGFloat = 16

    public static func size(for kind: FloatingBarKind) -> CGSize {
        switch kind {
        case .hidden:
            .zero
        case .listening(let labeled), .writing(let labeled), .ready(let labeled):
            CGSize(width: labeled ? labeledWidth : narrowWidth, height: barHeight)
        case .paused:
            CGSize(width: labeledWidth, height: barHeight)
        case .notice(.meeting):
            meetingNoticeSize
        case .notice:
            noticeSize
        case .meeting:
            meetingSize
        }
    }

    /// Bottom-center of `usable`, 12 pt up. Moves above `avoiding` when that rect would cover the bar,
    /// otherwise to the top of `usable`. Clamped inside `usable`.
    public static func frame(usable: CGRect, size: CGSize, avoiding: CGRect?) -> CGRect {
        guard size.width > 0, size.height > 0, usable.width > 0, usable.height > 0 else { return .zero }
        var frame = CGRect(
            x: usable.midX - size.width / 2,
            y: usable.minY + edgeMargin,
            width: size.width,
            height: size.height)
        frame = clamp(frame, to: usable)
        guard let avoiding, frame.intersects(avoiding) else { return frame }
        var above = frame
        above.origin.y = avoiding.maxY + edgeMargin
        above = clamp(above, to: usable)
        if above.intersects(avoiding) {
            var top = frame
            top.origin.y = usable.maxY - size.height - edgeMargin
            return clamp(top, to: usable)
        }
        return above
    }

    /// The panel frame that holds `bar` plus the shadow margin.
    public static func panelFrame(around bar: CGRect) -> CGRect {
        bar.insetBy(dx: -shadowMargin, dy: -shadowMargin)
    }

    private static func clamp(_ frame: CGRect, to usable: CGRect) -> CGRect {
        var frame = frame
        if frame.maxX > usable.maxX { frame.origin.x = usable.maxX - frame.width }
        if frame.minX < usable.minX { frame.origin.x = usable.minX }
        if frame.maxY > usable.maxY { frame.origin.y = usable.maxY - frame.height }
        if frame.minY < usable.minY { frame.origin.y = usable.minY }
        return frame
    }
}

public enum FloatingBarReducer {
    /// Maps a smoothed dBFS level onto 0...1. Values at or below the floor are empty.
    public static func fillFraction(_ levelDBFS: Double) -> CGFloat {
        guard levelDBFS.isFinite else { return 0 }
        let floor = FloatingBarMotion.loudnessFloorDBFS
        let clamped = min(0, max(floor, levelDBFS))
        return CGFloat((clamped - floor) / -floor)
    }

    public static func timerText(_ elapsed: TimeInterval) -> String {
        let total = Int(elapsed.rounded(.down))
        let minutes = total / 60
        let seconds = total % 60
        return "\(minutes):" + (seconds < 10 ? "0" : "") + "\(seconds)"
    }

    /// Meeting mode (add-meeting-capture D15): recording fills from the louder track's level exactly as dictation
    /// fills; paused keeps the last fill frozen.
    public static func meeting(
        _ model: FloatingBarModel, _ state: MeetingBarState, reduceMotion: Bool
    ) -> FloatingBarModel {
        var next = model
        next.kind = .meeting(state)
        next.reduceMotion = reduceMotion
        next.showStreak = false
        next.finalizingSince = nil
        next.startedAt = nil
        next.frozenElapsed = nil
        if case .recording(_, let level) = state { next.fill = fillFraction(level) }
        return next
    }

    public static func step(_ model: FloatingBarModel, _ input: FloatingBarInput) -> FloatingBarModel {
        var next = model
        next.reduceMotion = input.reduceMotion
        let fraction = fillFraction(input.levelDBFS)
        switch input.kind {
        case .idle:
            next.kind = .hidden
            next.showStreak = false
            next.finalizingSince = nil
            next.startedAt = nil
            next.frozenElapsed = nil
        case .listening(let labeled):
            next.kind = .listening(labeled: labeled)
            next.showStreak = false
            next.finalizingSince = nil
            next.fill = fraction
            if let frozen = next.frozenElapsed {
                next.startedAt = input.at.addingTimeInterval(-frozen)
                next.frozenElapsed = nil
            } else if next.startedAt == nil {
                next.startedAt = input.at
            }
        case .paused:
            if next.frozenElapsed == nil {
                next.frozenElapsed = next.elapsed(at: input.at)
            }
            let labeled = labeled(of: next.kind)
            next.kind = .paused(labeled: labeled)
            next.showStreak = false
            next.finalizingSince = nil
        case .finalizing:
            if next.finalizingSince == nil { next.finalizingSince = input.at }
            let since = next.finalizingSince ?? input.at
            let waited = input.at.timeIntervalSince(since)
            let labeled = labeled(of: next.kind)
            if waited + 0.000_000_1 >= FloatingBarMotion.writingDelay {
                next.kind = .writing(labeled: labeled)
                next.showStreak = !input.reduceMotion
            } else {
                next.kind = .listening(labeled: labeled)
                next.showStreak = false
            }
        case .inserted:
            next.kind = .ready(labeled: labeled(of: next.kind))
            next.showStreak = false
            next.finalizingSince = nil
            next.fill = FloatingBarMotion.lowerLobeFraction
        case .failed(let notice):
            next.kind = .notice(notice)
            next.showStreak = false
            next.finalizingSince = nil
        }
        return next
    }

    private static func labeled(of kind: FloatingBarKind) -> Bool {
        switch kind {
        case .listening(let labeled), .writing(let labeled), .ready(let labeled), .paused(let labeled):
            labeled
        case .notice, .hidden, .meeting:
            false
        }
    }
}
