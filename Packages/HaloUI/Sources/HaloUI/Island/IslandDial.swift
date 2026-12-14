import CoreGraphics
import Foundation

/// Where wing and dial content sits. Wing x depends only on capture; dial y depends only on the menu bar (rule 6).
public enum IslandLayout {
    public static func wingCenterX(wing: CGFloat, n: CGFloat, leading: Bool) -> CGFloat {
        let outer = n / 2 + HaloTokens.Island.overdraw + wing
        if leading { return -outer + wing / 2 }
        return outer - wing / 2
    }

    public static func bodyTop(m: CGFloat) -> CGFloat { m + HaloTokens.Island.shoulder }

    public static func controlsY(m: CGFloat) -> CGFloat { bodyTop(m: m) + 84 }

    /// Notice and dial content stay on the notch axis, so a body-width change does not move them.
    public static func noticeButtonX(need: CGFloat, buttonWidth: CGFloat) -> CGFloat {
        need / 2 - HaloTokens.Spacing.md - buttonWidth / 2
    }

    public static func noticeContentY(m: CGFloat) -> CGFloat { bodyTop(m: m) + HaloTokens.Spacing.sm }
}

public enum IslandReveal: Sendable, Equatable {
    case closed
    case peek
    case open
    case notice
}

/// v1 reveal edges. Drop (V7, V8) is F4 and is not produced.
public enum RevealEdge: String, Sendable, Equatable, CaseIterable {
    case v1
    case v2
    case v3
    case v4
    case v5
    case v6
    case v9
    case v10
    case v11
}

public struct RevealMotion: Sendable, Equatable {
    public var animatesPosition: Bool
    public var animatesSize: Bool
    public var animatesPath: Bool
    public var polishLine: Bool
    public var opacityMilliseconds: Double

    public static func plan(_ edge: RevealEdge, reduceMotion: Bool, clickOnly: Bool) -> RevealMotion {
        let polish = edge == .v1 && clickOnly
        if reduceMotion {
            return RevealMotion(
                animatesPosition: false, animatesSize: false, animatesPath: false, polishLine: polish,
                opacityMilliseconds: HaloTokens.Motion.reduceMotionFade * 1_000)
        }
        let moves: Bool =
            switch edge {
            case .v1, .v2, .v3, .v4, .v5, .v6, .v9, .v10, .v11: true
            }
        return RevealMotion(
            animatesPosition: moves, animatesSize: moves, animatesPath: moves, polishLine: polish,
            opacityMilliseconds: 0)
    }
}

public struct DialControl: Sendable, Equatable, Identifiable {
    public var id: String
    /// The verb sentence: the help tag, the VoiceOver label and the menu item's accessibility label.
    public var help: String
    /// The glyph of an icon button (`labelled` false).
    public var symbol: String?
    public var labelled: Bool
    /// The short word a labelled button shows; the help tag carries the full sentence.
    public var title: String

    public var menuTitle: String { help }

    public init(id: String, help: String, symbol: String?, labelled: Bool, title: String? = nil) {
        self.id = id
        self.help = help
        self.symbol = symbol
        self.labelled = labelled
        self.title = title ?? help
    }
}

/// The dial's controls. A meeting control arrives with meeting capture, so none is shown before it ships.
public enum DialCatalog {
    public static func rest(chord: String) -> [DialControl] {
        [
            DialControl(
                id: "dictate", help: "Start dictation, \(chord)", symbol: nil, labelled: true, title: "Dictate"),
            DialControl(id: "repaste", help: "Paste last dictation again", symbol: "text.insert", labelled: false),
            DialControl(id: "copy", help: "Copy last dictation", symbol: "doc.on.doc", labelled: false),
            DialControl(id: "mode", help: "Choose how Halo listens", symbol: nil, labelled: true, title: "Mode"),
            DialControl(id: "hide", help: "Hide Halo", symbol: nil, labelled: true, title: "Hide"),
        ]
    }

    public static func capturing(paused: Bool) -> [DialControl] {
        [
            DialControl(
                id: "pause", help: paused ? "Resume dictation" : "Pause dictation", symbol: nil, labelled: true,
                title: paused ? "Resume" : "Pause"),
            DialControl(id: "insert", help: "Insert now", symbol: nil, labelled: true, title: "Insert"),
            DialControl(id: "cancel", help: "Cancel dictation", symbol: nil, labelled: true, title: "Cancel"),
            DialControl(id: "hide", help: "Hide Halo", symbol: nil, labelled: true, title: "Hide"),
        ]
    }

    public static func all(chord: String) -> [DialControl] {
        rest(chord: chord) + capturing(paused: false)
    }
}

public enum DialHover {
    /// Icon button chrome. Glyph ink-2 to ink; fill sunken to sidebar selection. Never gold, never scaled.
    public static func showsGold(hovered: Bool) -> Bool { false }

    public static func fillIsHover(_ hovered: Bool) -> Bool { hovered }
}

/// Head-truncates a partial transcript as one block, on word boundaries.
public enum TranscriptBlock {
    public static func headTruncate(words: [String], maxWords: Int) -> String {
        guard words.count > maxWords, maxWords > 0 else { return words.joined(separator: " ") }
        let kept = words.suffix(maxWords)
        return "… " + kept.joined(separator: " ")
    }
}

public struct DialModel: Sendable, Equatable {
    public enum Layout: Sendable, Equatable {
        case rest
        case capturing
    }

    public var layout: Layout
    public var showLastDictation: Bool
    public var hasLastDictation: Bool
    public var hoveredID: String?
    public var increaseContrast: Bool
    public var chord: String
    public var transcriptWords: [String]
    public var stateLabel: String
    public var accessibilityValue: String
    public var lastText: String
    public var hallmark: String
    public var paused: Bool
    /// Tap to start and stop, rather than hold to talk: the chord hint says which.
    public var tapToToggle: Bool
    /// Where the words will go while capturing ("Into Notes"), shown until live words arrive.
    public var destination: String

    public init(
        layout: Layout = .rest, showLastDictation: Bool = true, hasLastDictation: Bool = true,
        hoveredID: String? = nil, increaseContrast: Bool = false, chord: String = "Fn",
        transcriptWords: [String] = [], stateLabel: String = "Listening", accessibilityValue: String = "Rest",
        lastText: String = "", hallmark: String = "on this Mac", paused: Bool = false, tapToToggle: Bool = false,
        destination: String = ""
    ) {
        self.layout = layout
        self.showLastDictation = showLastDictation
        self.hasLastDictation = hasLastDictation
        self.hoveredID = hoveredID
        self.increaseContrast = increaseContrast
        self.chord = chord
        self.transcriptWords = transcriptWords
        self.stateLabel = stateLabel
        self.accessibilityValue = accessibilityValue
        self.lastText = lastText
        self.hallmark = hallmark
        self.paused = paused
        self.tapToToggle = tapToToggle
        self.destination = destination
    }

    public var controls: [DialControl] {
        switch layout {
        case .rest: DialCatalog.rest(chord: chord)
        case .capturing: DialCatalog.capturing(paused: paused)
        }
    }

    public var showsHallmark: Bool { layout == .rest && showLastDictation && hasLastDictation }

    public var showsLastText: Bool { showsHallmark }

    public var bodyHeight: CGFloat {
        if layout == .capturing || !showsLastText { return BodyWidth.dialHeightPlain }
        return BodyWidth.dialHeightWithLast
    }

    public func transcript(maxWords: Int) -> String {
        TranscriptBlock.headTruncate(words: transcriptWords, maxWords: maxWords)
    }

    /// The status line: the state while capturing, "Last dictation" above one, and nothing above the chord hint.
    public var header: String {
        if layout == .capturing { return stateLabel }
        return showsLastText ? "Last dictation" : ""
    }

    /// The chord hint at rest, worded for the key behavior.
    public var hint: String {
        tapToToggle ? "Press \(chord) to start and stop dictating" : "Hold \(chord) to dictate"
    }

    /// The capturing text block: the live words, or where they will go until there are any.
    public var capturingText: String {
        transcriptWords.isEmpty ? destination : transcript(maxWords: 12)
    }
}

public enum NoticeKind: String, Sendable, Equatable, CaseIterable {
    case couldNotType
    case noField
    case transcriptionFailed
    case microphone
    case accessibility
    case heardNothing

    /// Measured need from design.md 9.5.
    public var need: CGFloat {
        switch self {
        case .couldNotType: 266.8
        case .noField: 222.7
        case .transcriptionFailed: 232.9
        case .microphone: 311.1
        case .accessibility: 271.5
        case .heardNothing: 258.9
        }
    }

    public var title: String {
        switch self {
        case .couldNotType: "Couldn't type into Figma."
        case .noField: "No text field."
        case .transcriptionFailed: "Couldn't transcribe."
        case .microphone: "Microphone unavailable"
        case .accessibility: "Halo can't type into apps yet"
        case .heardNothing: "Halo heard nothing."
        }
    }

    public var showsGold: Bool { false }

    /// The no-field notice's words and action (add-dictation-history D13), the bar's copy: Open when the dictation
    /// was saved to Dictations, Paste when its words were only copied.
    public static func noFieldNotice(saved: Bool) -> (title: String, action: String) {
        (FloatingBarNotice.noTextField(saved: saved).message, saved ? "Open" : "Paste")
    }
}

public enum NoticeWidth {
    public static func body(kind: NoticeKind, wL: CGFloat, wR: CGFloat, n: CGFloat) -> CGFloat {
        BodyWidth.width(need: kind.need, kind: .notice, wL: wL, wR: wR, n: n)
    }
}

/// 4 s lifetime, paused over the notice, then 240 ms after the pointer leaves.
public struct NoticeClock: Sendable, Equatable {
    public var remaining: TimeInterval
    public var hovered: Bool
    public var leaveRemaining: TimeInterval?
    public var showsGold: Bool

    public init() {
        remaining = 4
        hovered = false
        leaveRemaining = nil
        showsGold = false
    }

    public mutating func advance(dt: TimeInterval, pointerInside: Bool) {
        if pointerInside {
            hovered = true
            leaveRemaining = nil
            return
        }
        if hovered {
            let left = (leaveRemaining ?? HaloTokens.Island.openExitGraceMs / 1_000) - dt
            leaveRemaining = left
            return
        }
        remaining -= dt
    }

    public var closed: Bool {
        if hovered, let leaveRemaining { return leaveRemaining <= 0 }
        return remaining <= 0 && !hovered
    }
}

public enum NoticePointer: Sendable, Equatable {
    case onInsert
    case inNoticeRows
}

/// Open dial to notice (V11). Old rows leave before new rows enter. Clicks wait 300 ms.
public struct DialSwapFrame: Sendable, Equatable {
    public var oldRows: Bool
    public var newRows: Bool
    public var acceptsClicks: Bool
    public var deliversBelow: Bool
    public var controlsY: CGFloat
    public var bodyHeight: CGFloat
    public var noticeContentY: CGFloat
    public var panelHeight: CGFloat
}

public enum DialSwap {
    public static let contentOut: TimeInterval = 0.1
    public static let clickGuard: TimeInterval = 0.3
    public static let retractPerceptual: TimeInterval = HaloTokens.Motion.retract

    public static func frame(at t: TimeInterval, m: CGFloat, fromHeight: CGFloat, toHeight: CGFloat) -> DialSwapFrame {
        let leaving = t < contentOut
        let y = IslandLayout.controlsY(m: m)
        return DialSwapFrame(
            oldRows: leaving, newRows: !leaving, acceptsClicks: t >= clickGuard, deliversBelow: false, controlsY: y,
            bodyHeight: leaving ? fromHeight : toHeight, noticeContentY: IslandLayout.noticeContentY(m: m),
            panelHeight: leaving ? fromHeight : toHeight)
    }

    /// Notice replacing the open dial. The body stays tall while the pointer is still on Insert.
    public static func noticeReplacing(
        at t: TimeInterval, m: CGFloat, pointer: NoticePointer, shrinkAge: TimeInterval?
    ) -> DialSwapFrame {
        let leaving = t < contentOut
        let tall = BodyWidth.dialHeightPlain
        let short = BodyWidth.noticeHeight
        let shrinking = pointer == .inNoticeRows
        let done = shrinking && (shrinkAge ?? 0) >= retractPerceptual
        let body = shrinking ? (done ? short : tall) : tall
        let clicks = t >= clickGuard
        return DialSwapFrame(
            oldRows: leaving, newRows: !leaving, acceptsClicks: clicks, deliversBelow: false,
            controlsY: IslandLayout.controlsY(m: m), bodyHeight: body,
            noticeContentY: IslandLayout.noticeContentY(m: m), panelHeight: done ? short : body)
    }
}

/// v1 Strike timings. Every insertion is unverified until F2, so dispatch plays the Strike.
public enum StrikeInput: Sendable, Equatable {
    case dispatched
    case pasteError
    case noField
    case cancel
}

public enum StrikeEnding: Sendable, Equatable {
    case strike
    case failure
    case noField
    case cancel
}

public enum StrikePhase: Sendable, Equatable {
    case idle
    case holding
    case landing
    case retargeted
}

public struct StrikeDirector: Sendable, Equatable {
    public var showLatency: Bool
    public var phase: StrikePhase

    public init(showLatency: Bool = true) {
        self.showLatency = showLatency
        phase = .idle
    }

    public mutating func resolve(_ input: StrikeInput) -> StrikeEnding {
        switch input {
        case .dispatched:
            phase = .holding
            return .strike
        case .pasteError:
            phase = .idle
            return .failure
        case .noField:
            phase = .idle
            return .noField
        case .cancel:
            phase = .idle
            return .cancel
        }
    }

    /// Close offset from the Strike instant. Nil when the island does not land in the housing.
    public func closeOffset(for ending: StrikeEnding) -> TimeInterval? {
        guard ending == .strike else { return nil }
        if showLatency { return HaloTokens.Motion.hold + HaloTokens.Motion.stamp }
        return HaloTokens.Motion.stamp
    }

    public mutating func beginLanding() {
        if phase == .holding { phase = .landing }
    }

    /// A hotkey during the hold or the land retargets outward.
    public mutating func hotkey() {
        if phase == .holding || phase == .landing { phase = .retargeted }
    }
}
