import AppKit
import CoreText
import Foundation
import HaloCore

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
    /// The meter's frame rates: the display's own, or at most 60 in Low Power Mode (DESIGN.md, 2026-12-05).
    static func meterRate(lowPower: Bool) -> CAFrameRateRange {
        lowPower ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60) : .default
    }
    /// Hovering a paused bar draws the hourglass's figure-eight once in ink (add-small-requests D5).
    public static let hoverTrace: TimeInterval = 0.42
    /// The pointer must be away this long before the figure-eight draws again, so jitter at the edge never flickers.
    public static let hoverTraceRest: TimeInterval = 1
}

/// When hovering the bar draws the figure-eight (add-small-requests D5).
struct HoverTrace: Equatable {
    /// Bumped for each trace to play.
    private(set) var count = 0
    private var leftAt: Date?
    private var inside = false

    /// The pointer came in. A live mark or Reduce Motion plays nothing.
    mutating func enter(at now: Date, plays: Bool) {
        guard !inside else { return }
        inside = true
        let rested = leftAt.map { now.timeIntervalSince($0) >= FloatingBarMotion.hoverTraceRest } ?? true
        if plays, rested { count += 1 }
    }

    mutating func leave(at now: Date) {
        guard inside else { return }
        inside = false
        leftAt = now
    }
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

/// The language of the dictation on screen, shown only when the owner dictates in more than one
/// (add-writing-styles-and-languages D7): a two-letter code to see and the name to hear.
public struct ShownLanguage: Equatable, Sendable {
    public var code: String
    public var name: String

    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }

    public init(_ language: DictationLanguage, locale: Locale = .current) {
        self.init(code: language.code, name: language.displayName(locale: locale))
    }
}

/// What the bar is showing. `labeled` is toggle or hands-free; push-to-talk stays narrow.
public enum FloatingBarKind: Equatable, Sendable {
    case hidden
    case listening(labeled: Bool)
    case writing(labeled: Bool)
    case ready(labeled: Bool)
    case paused(labeled: Bool)
    /// One of Halo's notices, the same value the notch draws (improve-notch-island D16).
    case notice(HaloNotice)
    /// A meeting records or is paused (add-meeting-capture D15).
    case meeting(MeetingBarState)
    /// A meeting notice with its own buttons (add-meeting-capture D5, D12, D15). It stays on the bar until the
    /// meeting notices move to the toast presenter (task 17.5, issue #116).
    case meetingNotice(MeetingNotice)

    /// Only a still mark draws its figure-eight under the pointer; Listening and Writing already move and Ready is
    /// on screen for a moment.
    var tracesOnHover: Bool {
        if case .paused = glyphKind { return true }
        return false
    }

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

/// One observation of dictation, plus the clock and the Reduce Motion flag.
public struct FloatingBarInput: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case idle
        case listening(labeled: Bool)
        case paused
        case finalizing
        case inserted
        /// A notice for the bar's card (improve-notch-island D16).
        case notice(HaloNotice)
        /// A meeting notice (add-meeting-capture D15).
        case meetingNotice(MeetingNotice)
    }

    public var kind: Kind
    /// Smoothed input level in dBFS.
    public var levelDBFS: Double
    public var reduceMotion: Bool
    public var at: Date
    /// Keep the live mark but omit the reading and controls for the hidden-status-item fallback.
    public var markOnly: Bool
    /// The speech model is being prepared again after a macOS update, so a dictation that is Writing may take
    /// longer (add-model-self-test D16).
    public var gettingReady: Bool
    /// The hold is a voice command: the bar says so in its one word (add-voice-commands D14).
    public var command: Bool
    /// The session's language, nil while the owner dictates in one language.
    public var language: ShownLanguage?

    public init(
        kind: Kind, levelDBFS: Double, reduceMotion: Bool, at: Date, markOnly: Bool = false,
        gettingReady: Bool = false, command: Bool = false, language: ShownLanguage? = nil
    ) {
        self.kind = kind
        self.levelDBFS = levelDBFS
        self.reduceMotion = reduceMotion
        self.at = at
        self.markOnly = markOnly
        self.gettingReady = gettingReady
        self.command = command
        self.language = language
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
    public fileprivate(set) var markOnly = false
    /// Listening and Writing are for a voice command (add-voice-commands D14).
    public var command: Bool
    /// Words Writing adds after `FloatingBarMotion.gettingReadyDelay`; nil in every other state.
    public var writingNote: FloatingBarWritingNote?
    /// The dictation's language; nil outside a dictation and with one language.
    public var language: ShownLanguage?

    public init(
        kind: FloatingBarKind = .hidden,
        fill: CGFloat = 0,
        showStreak: Bool = false,
        reduceMotion: Bool = false,
        startedAt: Date? = nil,
        frozenElapsed: TimeInterval? = nil,
        finalizingSince: Date? = nil,
        writingNote: FloatingBarWritingNote? = nil,
        command: Bool = false,
        language: ShownLanguage? = nil
    ) {
        self.kind = kind
        self.fill = fill
        self.showStreak = showStreak
        self.reduceMotion = reduceMotion
        self.startedAt = startedAt
        self.frozenElapsed = frozenElapsed
        self.finalizingSince = finalizingSince
        self.writingNote = writingNote
        self.command = command
        self.language = language
    }

    public static let hidden = FloatingBarModel()

    /// The state's size before any timer passes an hour.
    public var size: CGSize {
        noteSize ?? commandSize ?? FloatingBarFrame.size(for: kind, showsLanguage: languageCode != nil)
    }

    /// The code the bar draws after its label. The bar reduced to its mark shows none, a Writing note needs the whole
    /// width, and a voice command has its own word.
    public var languageCode: String? {
        guard !markOnly, writingNote == nil, !command else { return nil }
        switch kind {
        case .listening, .paused, .writing, .ready: return language?.code
        case .hidden, .notice, .meeting, .meetingNotice: return nil
        }
    }

    /// Writing with words takes the notice width at bar height (add-model-self-test D16).
    private var noteSize: CGSize? {
        guard case .writing = kind, writingNote != nil else { return nil }
        return CGSize(width: FloatingBarFrame.noticeSize.width, height: FloatingBarFrame.barHeight)
    }

    private var commandSize: CGSize? {
        guard showsCommand else { return nil }
        return CGSize(width: FloatingBarFrame.commandWidth, height: FloatingBarFrame.barHeight)
    }

    private var showsCommand: Bool {
        guard command, !markOnly else { return false }
        switch kind {
        case .listening, .writing: return true
        default: return false
        }
    }

    /// The bar's size at `date`: a labeled bar widens once its timer reads h:mm:ss.
    public func size(at date: Date) -> CGSize {
        noteSize ?? commandSize
            ?? FloatingBarFrame.size(
                for: kind, pastAnHour: elapsed(at: date) >= FloatingBarFrame.hour, showsLanguage: languageCode != nil)
    }

    /// The notice on the card, or nil when the bar shows a dictation.
    public var notice: HaloNotice? {
        if case .notice(let notice) = kind { return notice }
        return nil
    }

    public func elapsed(at date: Date) -> TimeInterval {
        if let frozenElapsed { return max(0, frozenElapsed) }
        guard let startedAt else { return 0 }
        return max(0, date.timeIntervalSince(startedAt))
    }

    /// The dictation timer. A meeting's timer is its own `h:mm:ss` (`MeetingBarState.timerText`).
    public func showsTimer(at date: Date) -> Bool {
        guard !markOnly else { return false }
        switch kind {
        case .paused:
            return true
        case .listening(let labeled):
            return labeled || elapsed(at: date) >= FloatingBarMotion.pushToTalkTimer
        case .writing, .ready, .notice, .hidden, .meeting, .meetingNotice:
            return false
        }
    }

    /// Visible label. Push-to-talk listening and writing keep it off the bar; VoiceOver still has one.
    public var visibleLabel: String? {
        guard !markOnly else { return nil }
        if showsCommand { return writingNote?.text ?? Self.commandLabel }
        return switch kind {
        case .listening(let labeled): labeled ? "Listening" : nil
        case .writing(let labeled): writingNote?.text ?? (labeled ? "Writing" : nil)
        case .paused: "Paused"
        case .ready, .notice, .hidden, .meetingNotice: nil
        case .meeting(let state): state.label
        }
    }

    public static let commandLabel = "Command"

    public var accessibilityLabel: String {
        switch kind {
        case .listening:
            command
                ? IslandCaptureCopy.listeningForCommand : language.map { "Listening, \($0.name)" } ?? "Listening"
        case .writing:
            writingNote.map { "Writing. \($0.text)" } ?? (command ? IslandCaptureCopy.recognizingCommand : "Writing")
        case .paused: "Dictation paused"
        case .ready: "Text inserted"
        case .notice(let notice):
            [notice.accessibilityTitle, notice.accessibilityDetail].compactMap { $0 }.joined(separator: " ")
        case .meeting(let state): state.accessibilityLabel
        case .meetingNotice(let notice): notice.accessibilityLabel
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
        guard !markOnly else { return false }
        return switch kind {
        // A command is spoken in one hold and cannot pause.
        case .listening(let labeled): !command && (labeled || hovering)
        case .paused: true
        case .writing, .ready, .notice, .hidden, .meeting, .meetingNotice: false
        }
    }

    public func showsHide(hovering: Bool) -> Bool {
        guard !markOnly else { return false }
        return switch kind {
        case .listening(let labeled), .writing(let labeled), .ready(let labeled):
            labeled || hovering
        case .paused: true
        case .notice, .hidden, .meeting, .meetingNotice: false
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

    /// The Pause or Resume tag, with the recorded chord when there is one.
    public func pauseHelp(shortcut: String?) -> String {
        guard let shortcut, !shortcut.isEmpty else { return pauseAccessibilityLabel }
        return "\(pauseAccessibilityLabel) (\(shortcut))"
    }

    public var hideHelp: String { "Hide the bar for this dictation" }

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
    /// The pill under the mark (add-small-requests D5): a full capsule, wider than it is tall, 4 pt inside the bar.
    public static let wellSize = CGSize(width: 40, height: 28)
    public static let narrowWidth: CGFloat = 124
    public static let labeledWidth: CGFloat = 248
    /// The mark, the word Command, and the timer or Hide.
    public static let commandWidth: CGFloat = 180
    /// A labeled bar whose timer reads h:mm:ss, so the label and the timer both fit whole.
    public static let labeledHourWidth: CGFloat = 268
    /// From here the timer reads h:mm:ss.
    public static let hour: TimeInterval = 3_600
    /// The notice card's width and its smallest height; it grows to `noticeMaxHeight` for two-line text.
    public static let noticeSize = CGSize(width: 320, height: 56)
    public static let noticeMaxHeight: CGFloat = 96
    /// 320 − 2 × 12 padding − 28 mark − 8 − 28 action − 8 (improve-notch-island D16).
    public static let noticeTextColumn: CGFloat = 224
    /// The two-letter language code and its gap, added to every dictation state while the owner dictates in more than
    /// one language (add-writing-styles-and-languages D7). Every state gets it, so the bar keeps its width as the text
    /// lands.
    public static let languageWidth: CGFloat = 26
    /// Meeting notices are wider, so each one's text fits two lines beside its buttons (`MeetingNoticeFitTests`).
    public static let meetingNoticeSize = CGSize(width: 360, height: 56)
    /// Meeting recording and paused (DESIGN.md states table).
    public static let meetingSize = CGSize(width: 312, height: 36)
    public static let edgeMargin = HaloTokens.Spacing.md
    /// Room for the bar's whole shadow, which reaches 26 pt down (6 pt lower, 20 pt of blur).
    public static let shadowMargin: CGFloat = 28

    /// The state's size; `pastAnHour` widens a bar that shows the timer (listening and paused), which then reads
    /// h:mm:ss, and `showsLanguage` makes room for the language code.
    public static func size(
        for kind: FloatingBarKind, pastAnHour: Bool = false, showsLanguage: Bool = false
    ) -> CGSize {
        let code = showsLanguage ? languageWidth : 0
        let labeled = (pastAnHour ? labeledHourWidth : labeledWidth) + code
        switch kind {
        case .hidden:
            return .zero
        case .listening(let isLabeled):
            return CGSize(width: isLabeled ? labeled : narrowWidth + code, height: barHeight)
        case .writing(let isLabeled), .ready(let isLabeled):
            return CGSize(width: (isLabeled ? labeledWidth : narrowWidth) + code, height: barHeight)
        case .paused:
            return CGSize(width: labeled, height: barHeight)
        case .notice(let notice):
            return CGSize(width: noticeSize.width, height: noticeHeight(for: notice))
        case .meetingNotice:
            return meetingNoticeSize
        case .meeting:
            return meetingSize
        }
    }

    /// Lines the card gives the title and the detail in its 224 pt column (SF 13 Medium, SF 12).
    public static func noticeLines(for notice: HaloNotice) -> (title: Int, detail: Int) {
        let title = lineCount(notice.title, NSFont.systemFont(ofSize: 13, weight: .medium))
        let detail = notice.detail.map { lineCount($0, NSFont.systemFont(ofSize: 12)) } ?? 0
        return (title, detail)
    }

    /// The card grows from 56 to at most 96 pt: 8 pt above and below, the title (16 pt lines), the detail
    /// (15 pt lines) and the action's verb as a caption line (14 pt), 2 pt apart.
    public static func noticeHeight(for notice: HaloNotice) -> CGFloat {
        let lines = noticeLines(for: notice)
        var text = CGFloat(min(lines.title, 2)) * 16
        if lines.detail > 0 { text += 2 + CGFloat(min(lines.detail, 2)) * 15 }
        if notice.action != nil { text += 2 + 14 }
        return min(max(text + 16, noticeSize.height), noticeMaxHeight)
    }

    static func lineCount(_ text: String, _ font: NSFont, width: CGFloat = noticeTextColumn) -> Int {
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 10_000), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
        return CFArrayGetCount(CTFrameGetLines(frame))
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

    /// The frame that holds the shadow of `bar`. The live bar draws it in a panel of its own, which never takes a click.
    public static func shadowFrame(around bar: CGRect) -> CGRect {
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

    /// `m:ss`, then `h:mm:ss` from an hour.
    public static func timerText(_ elapsed: TimeInterval) -> String {
        let total = max(0, Int(elapsed.rounded(.down)))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let seconds = total % 60
        let tail = (seconds < 10 ? "0" : "") + "\(seconds)"
        guard hours > 0 else { return "\(minutes):" + tail }
        return "\(hours):" + (minutes < 10 ? "0" : "") + "\(minutes):" + tail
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
        next.writingNote = nil
        next.command = false
        next.language = nil
        if case .recording(_, let level) = state { next.fill = fillFraction(level) }
        return next
    }

    public static func step(_ model: FloatingBarModel, _ input: FloatingBarInput) -> FloatingBarModel {
        var next = model
        next.reduceMotion = input.reduceMotion
        next.markOnly = input.markOnly
        next.command = input.command
        next.writingNote = nil
        next.language = input.language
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
        case .notice(let notice):
            next.kind = .notice(notice)
            next.showStreak = false
            next.finalizingSince = nil
        case .meetingNotice(let notice):
            next.kind = .meetingNotice(notice)
            next.showStreak = false
            next.finalizingSince = nil
        }
        return next
    }

    private static func labeled(of kind: FloatingBarKind) -> Bool {
        switch kind {
        case .listening(let labeled), .writing(let labeled), .ready(let labeled), .paused(let labeled):
            labeled
        case .notice, .hidden, .meeting, .meetingNotice:
            false
        }
    }
}

/// Where a dictation with no text field was kept besides the clipboard (add-notes-editor D17): Dictations when
/// history is on and the library is open, Today when "Also add to Today" is on and the library is writable. The
/// no-field toast names them (`NoticeCatalog.noField(savedTo:)`).
public struct NoFieldDestinations: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let dictations = NoFieldDestinations(rawValue: 1 << 0)
    public static let today = NoFieldDestinations(rawValue: 1 << 1)
}
