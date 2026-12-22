import CoreGraphics
import Foundation
import QuartzCore

/// Dictation capture as the island shows it (improve-notch-island D11, O4). Writing and Ready are the floating
/// bar's renditions; a dictation that ends without Ready goes back to rest, and its notice is `NoticeQueue`'s.
/// A meeting is not a capture state here: the renderer draws it at the notch from `MeetingPresence`
/// (add-notch-meetings D1, D4).
public enum IslandCapture: Sendable, Equatable {
    case rest
    case warming
    case listening
    case paused
    /// The bar's Writing: the fill holds for 150 ms, then one gold streak.
    case writing
    /// The bar's Ready: the lower lobe fills and the mark half-turns, the latency figure stamps in.
    case ready
    case hidden
}

/// Trailing-wing reading. Pending and unknown draw nothing until the timer (design.md 6.1).
public enum IslandDestination: Sendable, Equatable {
    case pending
    case field
    case tray
    case unknown
    case timer
    case noInput
    case figure
    case empty
}

public enum IslandMotionToken: String, Sendable, Equatable {
    case none
    case morph
    case quick
    case land
    case retract
    case reduceMotionFade
}

/// One capture step: the state, the wings, and the motion token for that edge.
public struct IslandStep: Sendable, Equatable {
    public var capture: IslandCapture
    public var leading: CGFloat
    public var trailing: CGFloat
    public var token: IslandMotionToken
    public var destination: IslandDestination
    public var showsLatencyFigure: Bool
    public var animatesPosition: Bool
    public var animatesSize: Bool
    public var animatesPath: Bool
    /// A notice from the hotkey path (P0), for `NoticeQueue`; the machine never draws it.
    public var notice: HaloNotice?

    public init(
        capture: IslandCapture, leading: CGFloat, trailing: CGFloat, token: IslandMotionToken,
        destination: IslandDestination,
        showsLatencyFigure: Bool = false, animatesPosition: Bool = false, animatesSize: Bool = false,
        animatesPath: Bool = false, notice: HaloNotice? = nil
    ) {
        self.capture = capture
        self.leading = leading
        self.trailing = trailing
        self.token = token
        self.destination = destination
        self.showsLatencyFigure = showsLatencyFigure
        self.animatesPosition = animatesPosition
        self.animatesSize = animatesSize
        self.animatesPath = animatesPath
        self.notice = notice
    }
}

public enum IslandEvent: Sendable, Equatable {
    /// The dictation key. Without a ready microphone nothing starts and the step carries B1. Whether Halo may
    /// type is not a hotkey question: an untrusted dictation still captures, and its outcome is D4.
    case hotkey(modelCold: Bool, microphoneReady: Bool, appName: String?)
    case modelReady
    case pause
    case resume
    case release(over150ms: Bool)
    case pasteDispatched(appName: String?)
    /// The dictation ended without Ready (not inserted, nothing heard, the microphone lost, transcription or the
    /// model failed). The wings retract; what happened is a notice (`NoticeMapping`, `NoticeQueue`).
    case ended
    case cancel
    case tick(elapsed: TimeInterval)
    case levels
    case focusResolved(hasField: Bool)
    case focusTimedOut
    case silence
    case silenceCleared
    case hide
    case show
    case holdFinished
    /// The speech model is being prepared again after a macOS update while this dictation is Writing
    /// (add-model-self-test D16); sent after 1 s of Writing.
    case gettingReady
}

/// The capture machine (improve-notch-island D11; v1 design.md 7.1 rows C1 to C14 and C23 to C25 without the
/// fault rows). Pure and clock-free.
public struct IslandMachine: Sendable, Equatable {
    public var capture: IslandCapture
    public var elapsed: TimeInterval
    public var destination: IslandDestination
    private var destinationBeforeSilence: IslandDestination?
    public var showLatency: Bool
    public var reduceMotion: Bool
    public var appName: String?
    public var widened: Bool
    /// Capture kept while the hull is hidden (C25).
    public var underlying: IslandCapture
    /// Writing waits on the speech model's preparation after a macOS update (add-model-self-test D16). Ends with
    /// Writing.
    public private(set) var gettingReady = false

    /// The capture the dictation is in, hidden or not: `underlying` while Hide Halo hides the hull.
    public var tracked: IslandCapture { capture == .hidden ? underlying : capture }

    public init(showLatency: Bool = true, reduceMotion: Bool = false) {
        capture = .rest
        elapsed = 0
        destination = .empty
        self.showLatency = showLatency
        self.reduceMotion = reduceMotion
        appName = nil
        widened = false
        underlying = .rest
    }

    public var accessibilityValue: String {
        switch capture {
        case .rest: "Rest"
        case .warming, .listening: "Listening"
        case .paused: "Dictation paused"
        case .writing: gettingReady ? IslandCaptureCopy.gettingReady : IslandCaptureCopy.writing
        case .ready: "Text inserted"
        case .hidden: "Hidden"
        }
    }

    @discardableResult
    public mutating func handle(_ event: IslandEvent) -> IslandStep {
        if capture == .hidden, event != .hide, event != .show { return whileHidden(event) }
        switch event {
        case .hotkey(let cold, let mic, let name):
            if !mic {
                var step = current(token: .none)
                var notice = NoticeCatalog.b1()
                notice.fromHotkey = true
                step.notice = notice
                return step
            }
            appName = name
            destinationBeforeSilence = nil
            if capture == .ready {
                return retargetListening()
            }
            if capture == .writing {
                return enterListening(token: .none)
            }
            destination = .pending
            elapsed = 0
            widened = false
            if cold {
                return apply(.warming, token: shape(.morph), destination: .pending)
            }
            return apply(.listening, token: shape(.morph), destination: .pending)
        case .modelReady:
            guard capture == .warming else { return current(token: .none) }
            return apply(.listening, token: .none, destination: destination)
        case .pause:
            guard capture == .listening else { return current(token: .none) }
            return apply(.paused, token: .none, destination: destination)
        case .resume:
            guard capture == .paused else { return current(token: .none) }
            return apply(.listening, token: .none, destination: destination)
        case .release(let over):
            if capture == .paused {
                return beginWriting()
            }
            guard capture == .listening || capture == .warming else { return current(token: .none) }
            if over { return beginWriting() }
            return beginReady()
        case .pasteDispatched(let name):
            if destination == .tray {
                return end(token: shape(.retract))
            }
            guard capture == .writing || capture == .listening || capture == .ready else {
                return current(token: .none)
            }
            appName = name ?? appName
            return beginReady()
        case .ended:
            guard capture != .rest, capture != .hidden else { return current(token: .none) }
            return end(token: shape(.retract))
        case .cancel:
            guard capture == .listening || capture == .paused || capture == .warming else {
                return current(token: .none)
            }
            return end(token: shape(.retract))
        case .tick(let time):
            elapsed = time
            return tick()
        case .levels:
            return current(token: .none)
        case .focusResolved(let hasField):
            guard capture == .listening || capture == .warming else { return current(token: .none) }
            destination = hasField ? .field : .tray
            return current(token: .quick)
        case .focusTimedOut:
            guard capture == .listening || capture == .warming else { return current(token: .none) }
            destination = .unknown
            return current(token: .none)
        case .silence:
            guard capture == .listening else { return current(token: .none) }
            if destination != .noInput { destinationBeforeSilence = destination }
            destination = .noInput
            return current(token: .quick)
        case .silenceCleared:
            guard destination == .noInput, let previous = destinationBeforeSilence else {
                return current(token: .none)
            }
            destinationBeforeSilence = nil
            destination = elapsed >= 5 ? .timer : previous
            return current(token: .quick)
        case .hide:
            underlying = capture == .hidden ? underlying : capture
            return apply(.hidden, token: .quick, destination: .empty, wings: (0, 0))
        case .show:
            let back = underlying
            return apply(back, token: .quick, destination: destination)
        case .holdFinished:
            guard capture == .ready else { return current(token: .none) }
            destination = .empty
            return apply(.rest, token: shape(.land), destination: .empty, wings: (0, 0))
        case .gettingReady:
            if capture == .writing { gettingReady = true }
            return current(token: .none)
        }
    }

    /// Hide Halo hides the hull, not the dictation: an event moves the kept capture as it would the shown one, so
    /// Show Halo returns to where the dictation is now, never to a capture that ended while hidden. A Ready reached
    /// while hidden lands at rest, since its flourish was never seen. Nothing draws.
    private mutating func whileHidden(_ event: IslandEvent) -> IslandStep {
        capture = underlying
        let step = handle(event)
        underlying = capture == .ready ? .rest : capture
        capture = .hidden
        var hidden = current(token: .none)
        hidden.notice = step.notice
        return hidden
    }

    /// Commits the hotkey animation and flushes it before capture work (design.md D4).
    @MainActor public static func commitHotkey(flush: () -> Void = { CATransaction.flush() }, capture: () -> Void) {
        CATransaction.begin()
        CATransaction.commit()
        flush()
        capture()
    }

    private mutating func beginWriting() -> IslandStep {
        apply(.writing, token: .none, destination: destination)
    }

    private mutating func beginReady() -> IslandStep {
        apply(.ready, token: .none, destination: .figure, latencyFigure: showLatency)
    }

    private mutating func enterListening(token: IslandMotionToken) -> IslandStep {
        destination = .pending
        elapsed = 0
        widened = false
        return apply(.listening, token: token, destination: .pending)
    }

    private mutating func retargetListening() -> IslandStep {
        destination = .pending
        return apply(.listening, token: shape(.morph), destination: .pending)
    }

    private mutating func end(token: IslandMotionToken) -> IslandStep {
        destination = .empty
        return apply(.rest, token: token, destination: .empty, wings: (0, 0))
    }

    private mutating func tick() -> IslandStep {
        var token: IslandMotionToken = .none
        if capture == .listening || capture == .warming, elapsed >= 5, destination != .timer, destination != .noInput,
            destination != .figure
        {
            destination = .timer
            token = .quick
        }
        let wings = wingPair(for: capture)
        if !widened, wings.0 >= HaloTokens.Island.wingMeeting - 0.1, capture != .rest {
            widened = true
            token = shape(.morph)
        }
        return current(token: token)
    }

    private func shape(_ token: IslandMotionToken) -> IslandMotionToken {
        if reduceMotion, token != .none, token != .quick { return .reduceMotionFade }
        return token
    }

    private func travels(_ token: IslandMotionToken) -> Bool {
        guard !reduceMotion else { return false }
        switch token {
        case .morph, .land, .retract: return true
        case .none, .quick, .reduceMotionFade: return false
        }
    }

    private func wingPair(for capture: IslandCapture) -> (CGFloat, CGFloat) {
        switch capture {
        case .rest, .hidden:
            return (0, 0)
        case .warming, .listening, .paused, .writing, .ready:
            if elapsed >= 3_600 { return (HaloTokens.Island.wingMeeting, HaloTokens.Island.wingMeeting) }
            return (HaloTokens.Island.wingCapturing, HaloTokens.Island.wingCapturing)
        }
    }

    private mutating func apply(
        _ next: IslandCapture, token: IslandMotionToken, destination: IslandDestination,
        latencyFigure: Bool = false, wings: (CGFloat, CGFloat)? = nil
    ) -> IslandStep {
        capture = next
        self.destination = destination
        if next != .hidden {
            underlying = next
            if next != .writing { gettingReady = false }
        }
        let pair = wings ?? wingPair(for: next)
        if pair.0 >= HaloTokens.Island.wingMeeting - 0.1 { widened = true }
        let move = travels(token)
        return IslandStep(
            capture: next, leading: pair.0, trailing: pair.1, token: token, destination: destination,
            showsLatencyFigure: latencyFigure,
            animatesPosition: move, animatesSize: move, animatesPath: move)
    }

    private func current(token: IslandMotionToken) -> IslandStep {
        let pair = wingPair(for: capture)
        let move = travels(token)
        return IslandStep(
            capture: capture, leading: pair.0, trailing: pair.1, token: token, destination: destination,
            animatesPosition: move, animatesSize: move, animatesPath: move)
    }
}

/// Notch labels and accessibility values, not posted announcements.
public enum IslandCaptureCopy {
    public static let paused = "Dictation paused"
    public static let writing = "Writing"
    /// Writing after 1 s while the speech model is prepared again after a macOS update (add-model-self-test D16).
    public static let gettingReady = "Writing, getting ready after the macOS update"
    /// A voice command (add-voice-commands D14).
    public static let listeningForCommand = "Listening for a command"
    public static let recognizingCommand = "Recognizing your command"

    public static func noInput(microphone: String) -> String {
        "No microphone input from \(microphone)"
    }

    public static func inserted(app: String, seconds: Double) -> String {
        let shown: String
        if seconds < 10 {
            shown = String(format: "%.2f", seconds)
        } else if seconds < 100 {
            shown = String(format: "%.1f", seconds)
        } else {
            shown = TimerFormat.latency(seconds)
        }
        return "Inserted into \(app), \(shown) seconds"
    }
}
