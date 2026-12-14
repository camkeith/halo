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
    /// Writing says why it is slow only after this long, so a normal dictation never shows the words
    /// (add-model-self-test D16).
    public static let gettingReadyDelay: TimeInterval = 1
}

/// Words the Writing state adds when a dictation waits on something the user should know about.
public enum FloatingBarWritingNote: Equatable, Sendable {
    /// The speech model is being prepared again after a macOS update (add-model-self-test D16, magic audit T23).
    case afterMacOSUpdate

    public var text: String {
        switch self {
        case .afterMacOSUpdate: "Getting ready after the macOS update"
        }
    }
}

/// What the bar is showing. `labeled` is toggle or hands-free; push-to-talk stays narrow.
public enum FloatingBarKind: Equatable, Sendable {
    case hidden
    case listening(labeled: Bool)
    case writing(labeled: Bool)
    case ready(labeled: Bool)
    case paused(labeled: Bool)
    case notice(FloatingBarNotice)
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
    /// Installed models whose files failed their SHA-256 at launch (add-model-self-test D17, magic audit T25):
    /// `names` in registry order, `bytes` the download Repair would make. Offline offers no Repair.
    case modelDamaged(names: [String], bytes: Int64, offline: Bool)
    /// Selected models whose check on this Mac failed after onboarding, in the order the user chose them
    /// (add-model-self-test D11). Settings opens Settings › Models, where the failure, Check Again and the way around
    /// it are.
    case modelCheckFailed(names: [String])

    public var message: String {
        switch self {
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
        case .modelDamaged(let names, _, let offline):
            Self.damaged(names) + (offline ? " Turn off Offline to repair it." : "")
        case .modelCheckFailed(let names):
            names.count == 1
                ? "\(names[0]) didn't pass its check on this Mac."
                : "\(names.count) models didn't pass their check on this Mac."
        }
    }

    private static func damaged(_ names: [String]) -> String {
        names.count == 1 ? "\(names[0]) is damaged." : "\(names.count) models are damaged."
    }

    /// The message and its second line as one sentence run, for VoiceOver and for the island, which shows one title.
    public var fullText: String {
        guard let detail else { return message }
        return "\(message) \(detail)"
    }

    /// A second line, when the message itself does not already say what to do.
    public var detail: String? {
        switch self {
        case .copiedInstead(let appName):
            if let appName, !appName.isEmpty { "Press \u{2318}V to paste." } else { nil }
        case .modelDamaged(_, let bytes, let offline):
            // The download leaves the Mac, so the size and the host are named before Repair (DESIGN.md honesty).
            offline ? nil : "Repair: \(ModelDownloadCopy.size(bytes)) from huggingface.co"
        default:
            nil
        }
    }

    /// The notice's one action: "Open" when it leads to Dictations, "Undo" for what Halo learned, "Add" for a
    /// confirmation, "Repair" for a damaged model, "Settings" for a failed model check; nil for the rest.
    public var actionTitle: String? {
        switch self {
        case .noTextField(let saved): saved ? "Open" : nil
        case .recovered: "Open"
        case .learned: "Undo"
        case .teachHaloConfirm: "Add"
        case .modelDamaged(_, _, let offline): offline ? nil : "Repair"
        case .modelCheckFailed: "Settings"
        default: nil
        }
    }

    /// What the action does, for VoiceOver.
    public var actionHint: String? {
        switch self {
        case .noTextField(saved: true), .recovered: "Opens Dictations"
        case .learned: "Undoes this change to your dictionary"
        case .teachHaloConfirm: "Adds it to your dictionary"
        case .modelDamaged(_, _, false): "Downloads the model again from huggingface.co"
        case .modelCheckFailed: "Opens Settings, Models"
        default: nil
        }
    }

    /// "Cancel" beside a confirmation's action; nil for the rest.
    public var cancelTitle: String? {
        switch self {
        case .teachHaloConfirm: "Cancel"
        case .modelDamaged(_, _, false): "Not Now"
        default: nil
        }
    }

    /// The bar's notice width: the repair notice carries two buttons and its download size, so it is wider.
    public var width: CGFloat {
        if case .modelDamaged = self { FloatingBarFrame.wideNoticeWidth } else { FloatingBarFrame.noticeSize.width }
    }

    public var status: HealthStatus {
        switch self {
        case .noTextField, .interrupted, .recovered, .learned, .teachHaloConfirm, .teachHaloNeedsSelection,
            .teachHaloNeedsCopy, .teachHaloTooLong, .teachHaloKnown:
            .info
        case .microphoneUnavailable, .noSpeechEngine, .transcriptionFailed, .teachHaloFailed, .modelDamaged,
            .modelCheckFailed:
            .problem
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
    /// The speech model is being prepared again after a macOS update, so a dictation that is Writing may take
    /// longer (add-model-self-test D16).
    public var gettingReady: Bool

    public init(kind: Kind, levelDBFS: Double, reduceMotion: Bool, at: Date, gettingReady: Bool = false) {
        self.kind = kind
        self.levelDBFS = levelDBFS
        self.reduceMotion = reduceMotion
        self.at = at
        self.gettingReady = gettingReady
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
    /// Words Writing adds after `FloatingBarMotion.gettingReadyDelay`; nil in every other state.
    public var writingNote: FloatingBarWritingNote?

    public init(
        kind: FloatingBarKind = .hidden,
        fill: CGFloat = 0,
        showStreak: Bool = false,
        reduceMotion: Bool = false,
        startedAt: Date? = nil,
        frozenElapsed: TimeInterval? = nil,
        finalizingSince: Date? = nil,
        writingNote: FloatingBarWritingNote? = nil
    ) {
        self.kind = kind
        self.fill = fill
        self.showStreak = showStreak
        self.reduceMotion = reduceMotion
        self.startedAt = startedAt
        self.frozenElapsed = frozenElapsed
        self.finalizingSince = finalizingSince
        self.writingNote = writingNote
    }

    public static let hidden = FloatingBarModel()

    public var size: CGSize {
        if case .writing = kind, writingNote != nil {
            return CGSize(width: FloatingBarFrame.noticeSize.width, height: FloatingBarFrame.barHeight)
        }
        return FloatingBarFrame.size(for: kind)
    }

    public func elapsed(at date: Date) -> TimeInterval {
        if let frozenElapsed { return max(0, frozenElapsed) }
        guard let startedAt else { return 0 }
        return max(0, date.timeIntervalSince(startedAt))
    }

    public func showsTimer(at date: Date) -> Bool {
        switch kind {
        case .paused:
            return true
        case .listening(let labeled):
            return labeled || elapsed(at: date) >= FloatingBarMotion.pushToTalkTimer
        case .writing, .ready, .notice, .hidden:
            return false
        }
    }

    /// Visible label. Push-to-talk listening and writing keep it off the bar; VoiceOver still has one.
    public var visibleLabel: String? {
        switch kind {
        case .listening(let labeled): labeled ? "Listening" : nil
        case .writing(let labeled): writingNote?.text ?? (labeled ? "Writing" : nil)
        case .paused: "Paused"
        case .ready, .notice, .hidden: nil
        }
    }

    public var accessibilityLabel: String {
        switch kind {
        case .listening: "Listening"
        case .writing: writingNote.map { "Writing. \($0.text)" } ?? "Writing"
        case .paused: "Dictation paused"
        case .ready: "Text inserted"
        case .notice(let notice): notice.message
        case .hidden: ""
        }
    }

    public var usesNarrowWidth: Bool {
        switch kind {
        case .writing(false): writingNote == nil
        case .listening(false), .ready(false): true
        default: false
        }
    }

    public func showsPause(hovering: Bool) -> Bool {
        switch kind {
        case .listening(let labeled): labeled || hovering
        case .paused: true
        case .writing, .ready, .notice, .hidden: false
        }
    }

    public func showsHide(hovering: Bool) -> Bool {
        switch kind {
        case .listening(let labeled), .writing(let labeled), .ready(let labeled):
            labeled || hovering
        case .paused: true
        case .notice, .hidden: false
        }
    }

    public var pauseAccessibilityLabel: String {
        if case .paused = kind { "Resume dictation" } else { "Pause dictation" }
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
    /// A notice with two buttons and a download size (`FloatingBarNotice.width`).
    public static let wideNoticeWidth: CGFloat = 400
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
        case .notice(let notice):
            CGSize(width: notice.width, height: noticeSize.height)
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

    public static func step(_ model: FloatingBarModel, _ input: FloatingBarInput) -> FloatingBarModel {
        var next = model
        next.reduceMotion = input.reduceMotion
        let fraction = fillFraction(input.levelDBFS)
        next.writingNote = nil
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
                if input.gettingReady, waited + 0.000_000_1 >= FloatingBarMotion.gettingReadyDelay {
                    next.writingNote = .afterMacOSUpdate
                }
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
        case .notice, .hidden:
            false
        }
    }
}
