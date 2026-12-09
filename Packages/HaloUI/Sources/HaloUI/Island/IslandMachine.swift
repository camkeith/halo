import CoreGraphics
import Foundation
import QuartzCore

/// Dictation capture as the island shows it (improve-notch-island D11, O4). Writing and Ready are the floating
/// bar's renditions; a dictation that ends without Ready goes back to rest, and its notice is `NoticeQueue`'s.
/// Meeting and always-on stay on the floating bar.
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
    public var announcement: String?
    public var highPriority: Bool
    public var showsLatencyFigure: Bool
    public var animatesPosition: Bool
    public var animatesSize: Bool
    public var animatesPath: Bool
    /// A notice from the hotkey path (P0), for `NoticeQueue`; the machine never draws it.
    public var notice: HaloNotice?

    public init(
        capture: IslandCapture, leading: CGFloat, trailing: CGFloat, token: IslandMotionToken,
        destination: IslandDestination, announcement: String? = nil, highPriority: Bool = false,
        showsLatencyFigure: Bool = false, animatesPosition: Bool = false, animatesSize: Bool = false,
        animatesPath: Bool = false, notice: HaloNotice? = nil
    ) {
        self.capture = capture
        self.leading = leading
        self.trailing = trailing
        self.token = token
        self.destination = destination
        self.announcement = announcement
        self.highPriority = highPriority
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
    case pasteDispatched(latencySeconds: Double?, appName: String?)
    /// The dictation ended without Ready (not inserted, nothing heard, the microphone lost, transcription or the
    /// model failed). The wings retract; what happened is a notice (`NoticeMapping`, `NoticeQueue`).
    case ended
    case cancel
    case tick(elapsed: TimeInterval)
    case levels
    case focusResolved(hasField: Bool)
    case focusTimedOut
    case silence(microphone: String)
    case silenceCleared
    case hide
    case show
    case holdFinished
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
    /// Whether a dictation is kept in Dictations now (history on and the library open), which words the no-field
    /// announcement (add-dictation-history D13).
    public var savesToDictations = true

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
        case .writing: "Writing"
        case .ready: "Text inserted"
        case .hidden: "Hidden"
        }
    }

    @discardableResult
    public mutating func handle(_ event: IslandEvent) -> IslandStep {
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
                return apply(.warming, token: shape(.morph), destination: .pending, announce: nil)
            }
            return apply(.listening, token: shape(.morph), destination: .pending, announce: nil)
        case .modelReady:
            guard capture == .warming else { return current(token: .none) }
            return apply(.listening, token: .none, destination: destination, announce: nil)
        case .pause:
            guard capture == .listening else { return current(token: .none) }
            return apply(
                .paused, token: .none, destination: destination,
                announce: IslandAnnouncer.paused.text, priority: false)
        case .resume:
            guard capture == .paused else { return current(token: .none) }
            return apply(.listening, token: .none, destination: destination, announce: nil)
        case .release(let over):
            if capture == .paused {
                return beginWriting()
            }
            guard capture == .listening || capture == .warming else { return current(token: .none) }
            if over { return beginWriting() }
            return beginReady(latency: nil, app: appName)
        case .pasteDispatched(let latency, let name):
            if destination == .tray {
                return end(token: shape(.retract))
            }
            guard capture == .writing || capture == .listening || capture == .ready else {
                return current(token: .none)
            }
            appName = name ?? appName
            return beginReady(latency: latency, app: appName)
        case .ended:
            guard capture != .rest, capture != .hidden else { return current(token: .none) }
            return end(token: shape(.retract))
        case .cancel:
            guard capture == .listening || capture == .paused || capture == .warming else {
                return current(token: .none)
            }
            let said = IslandAnnouncer.cancelled
            destination = .empty
            return apply(
                .rest, token: shape(.retract), destination: .empty, announce: said.text, wings: (0, 0))
        case .tick(let time):
            elapsed = time
            return tick()
        case .levels:
            return current(token: .none)
        case .focusResolved(let hasField):
            guard capture == .listening || capture == .warming else { return current(token: .none) }
            if hasField {
                destination = .field
                let said = IslandAnnouncer.listening(into: appName ?? "the app")
                return current(token: .quick, announcement: said.text, destination: .field)
            }
            destination = .tray
            let said = IslandAnnouncer.listeningNoField(saved: savesToDictations)
            return current(token: .quick, announcement: said.text, destination: .tray)
        case .focusTimedOut:
            guard capture == .listening || capture == .warming else { return current(token: .none) }
            destination = .unknown
            let said = IslandAnnouncer.listeningUnknown
            return current(token: .none, announcement: said.text, destination: .unknown)
        case .silence(let microphone):
            guard capture == .listening else { return current(token: .none) }
            if destination != .noInput { destinationBeforeSilence = destination }
            destination = .noInput
            let said = IslandAnnouncer.noInput(microphone: microphone)
            return current(token: .quick, announcement: said.text, destination: .noInput)
        case .silenceCleared:
            guard destination == .noInput, let previous = destinationBeforeSilence else {
                return current(token: .none)
            }
            destinationBeforeSilence = nil
            let next: IslandDestination = elapsed >= 5 ? .timer : previous
            destination = next
            return current(token: .quick, destination: next)
        case .hide:
            underlying = capture == .hidden ? underlying : capture
            return apply(.hidden, token: .quick, destination: .empty, announce: nil, wings: (0, 0))
        case .show:
            let back = underlying
            return apply(back, token: .quick, destination: destination, announce: nil)
        case .holdFinished:
            guard capture == .ready else { return current(token: .none) }
            destination = .empty
            return apply(.rest, token: shape(.land), destination: .empty, announce: nil, wings: (0, 0))
        }
    }

    /// Commits the hotkey animation and flushes it before capture work (design.md D4).
    @MainActor public static func commitHotkey(flush: () -> Void = { CATransaction.flush() }, capture: () -> Void) {
        CATransaction.begin()
        CATransaction.commit()
        flush()
        capture()
    }

    private mutating func beginWriting() -> IslandStep {
        apply(
            .writing, token: .none, destination: destination == .pending ? .pending : destination,
            announce: IslandAnnouncer.writing.text)
    }

    private mutating func beginReady(latency: Double?, app: String?) -> IslandStep {
        destination = .figure
        var said: String?
        if showLatency, let latency, let app {
            said = IslandAnnouncer.inserted(app: app, seconds: latency).text
        }
        return apply(.ready, token: .none, destination: .figure, announce: said, latencyFigure: showLatency)
    }

    private mutating func enterListening(token: IslandMotionToken) -> IslandStep {
        destination = .pending
        elapsed = 0
        widened = false
        return apply(.listening, token: token, destination: .pending, announce: nil)
    }

    private mutating func retargetListening() -> IslandStep {
        destination = .pending
        return apply(.listening, token: shape(.morph), destination: .pending, announce: nil)
    }

    private mutating func end(token: IslandMotionToken) -> IslandStep {
        destination = .empty
        return apply(.rest, token: token, destination: .empty, announce: nil, wings: (0, 0))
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
        return current(token: token, destination: destination)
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
        _ next: IslandCapture, token: IslandMotionToken, destination: IslandDestination, announce: String?,
        priority: Bool = false, latencyFigure: Bool = false, wings: (CGFloat, CGFloat)? = nil
    ) -> IslandStep {
        capture = next
        self.destination = destination
        if next != .hidden { underlying = next }
        let pair = wings ?? wingPair(for: next)
        if pair.0 >= HaloTokens.Island.wingMeeting - 0.1 { widened = true }
        let move = travels(token)
        return IslandStep(
            capture: next, leading: pair.0, trailing: pair.1, token: token, destination: destination,
            announcement: announce, highPriority: priority, showsLatencyFigure: latencyFigure,
            animatesPosition: move, animatesSize: move, animatesPath: move)
    }

    private func current(
        token: IslandMotionToken, announcement: String? = nil, destination: IslandDestination? = nil
    ) -> IslandStep {
        let pair = wingPair(for: capture)
        let move = travels(token)
        let shown = destination ?? self.destination
        return IslandStep(
            capture: capture, leading: pair.0, trailing: pair.1, token: token, destination: shown,
            announcement: announcement, animatesPosition: move, animatesSize: move, animatesPath: move)
    }
}

/// VoiceOver strings for capture changes (design.md 11.2). Reveal changes are silent.
public struct IslandUtterance: Sendable, Equatable {
    public var text: String
    public var highPriority: Bool

    public init(text: String, highPriority: Bool = false) {
        self.text = text
        self.highPriority = highPriority
    }
}

public enum IslandAnnouncer {
    public static func listening(into app: String) -> IslandUtterance {
        IslandUtterance(text: "Listening, into \(app)")
    }

    /// `saved` when the dictation is kept in Dictations; otherwise its words are only copied (D13).
    public static func listeningNoField(saved: Bool) -> IslandUtterance {
        IslandUtterance(
            text: saved
                ? "Listening, no text field, saving to Dictations" : "Listening, no text field, copying instead")
    }

    /// "Recovered 1 dictation." or "Recovered 3 dictations." (add-dictation-history D4).
    public static func recovered(count: Int) -> IslandUtterance {
        IslandUtterance(text: NoticeCatalog.l1(count: count).title)
    }

    public static var listeningUnknown: IslandUtterance {
        IslandUtterance(text: "Listening")
    }

    public static func noInput(microphone: String) -> IslandUtterance {
        IslandUtterance(text: "No microphone input from \(microphone)")
    }

    public static var paused: IslandUtterance {
        IslandUtterance(text: "Dictation paused")
    }

    public static var writing: IslandUtterance {
        IslandUtterance(text: "Writing")
    }

    public static func inserted(app: String, seconds: Double) -> IslandUtterance {
        let shown: String
        if seconds < 10 {
            shown = String(format: "%.2f", seconds)
        } else if seconds < 100 {
            shown = String(format: "%.1f", seconds)
        } else {
            shown = TimerFormat.latency(seconds)
        }
        return IslandUtterance(text: "Inserted into \(app), \(shown) seconds")
    }

    public static func couldNotType(app: String) -> IslandUtterance {
        IslandUtterance(text: "Couldn't type into \(app), copied instead", highPriority: true)
    }

    public static var cancelled: IslandUtterance {
        IslandUtterance(text: "Dictation cancelled")
    }

    /// Pointer-only reveal changes are not announced.
    public static func reveal() -> IslandUtterance? { nil }
}
