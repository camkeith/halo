import CoreGraphics
import Foundation
import QuartzCore

/// Dictation capture as the island shows it (design.md 3, 6.1). Meeting and always-on stay on the floating bar (D17).
public enum IslandCapture: Sendable, Equatable {
    case rest
    case warming
    case listening
    case paused
    case processing
    case strike
    case fault(IslandFault)
    case hidden
}

public enum IslandFault: Sendable, Equatable {
    case couldNotType
    case pasteboardRejected
    /// The words were held for Paste Last, not typed and not copied.
    case held(IslandHold)
    case noField
    case transcriptionFailed
    case microphone
    case accessibility
    case heardNothing
    case model
    /// Launch recovery transcribed dictations (add-dictation-history D4); shown only from rest.
    case recovered
    /// What learning or Teach Halo did (add-personalization D17); shown only from rest.
    case personal
}

/// Why a dictation was held for Paste Last instead of typed. Nothing went on the clipboard, so the notice never says
/// it was copied. The title is the island's short form of the floating bar's sentence, which VoiceOver hears.
public enum IslandHold: Sendable, Equatable, CaseIterable {
    case focusChanged
    case pausedTooLong
    case interrupted
    case secureField

    public var notice: FloatingBarNotice {
        switch self {
        case .focusChanged: .focusChanged
        case .pausedTooLong: .pausedTooLong
        case .interrupted: .interrupted
        case .secureField: .secureField
        }
    }

    public var title: String {
        switch self {
        case .focusChanged: "Not inserted: you switched apps."
        case .pausedTooLong: "Paused too long, so not inserted."
        case .interrupted: "Interrupted by sleep."
        case .secureField: "Not typed into a password field."
        }
    }

    /// Paste inserts the held words with Paste Last. Words meant for a password field are not offered again.
    public var offersPaste: Bool { self != .secureField }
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
    case wingsLead
    case reduceMotionFade
}

/// One capture step: the state, the neck, and the motion token for that edge.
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
    public var showsChamber: Bool
    public var fullGoldRibbon: Bool
    public var rightWingText: String?

    public init(
        capture: IslandCapture, leading: CGFloat, trailing: CGFloat, token: IslandMotionToken,
        destination: IslandDestination, announcement: String? = nil, highPriority: Bool = false,
        showsLatencyFigure: Bool = false, animatesPosition: Bool = false, animatesSize: Bool = false,
        animatesPath: Bool = false, showsChamber: Bool = false, fullGoldRibbon: Bool = false,
        rightWingText: String? = nil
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
        self.showsChamber = showsChamber
        self.fullGoldRibbon = fullGoldRibbon
        self.rightWingText = rightWingText
    }
}

public enum IslandEvent: Sendable, Equatable {
    case hotkey(modelCold: Bool, microphoneReady: Bool, accessibilityTrusted: Bool, appName: String?)
    case modelReady
    case pause
    case resume
    case release(over150ms: Bool)
    case pasteDispatched(latencySeconds: Double?, appName: String?)
    case pasteFailed(appName: String)
    /// The words were held for Paste Last (`IslandHold`).
    case held(IslandHold)
    case noTextField
    case cancel
    case nothingHeard
    case microphoneLost
    case modelFailed
    case transcriptionFailed
    case noticeEnded
    case retry
    case tick(elapsed: TimeInterval)
    case levels
    case focusResolved(hasField: Bool)
    case focusTimedOut
    /// Launch recovery transcribed `count` dictations (add-dictation-history D4).
    case recovered(count: Int)
    /// A learning or Teach Halo notice, announced as displayed (add-personalization D17).
    case personal(message: String)
    case silence(microphone: String)
    case silenceCleared
    case hide
    case show
    case holdFinished
}

/// v1 capture machine (design.md 7.1 rows C1 to C14 and C23 to C25). Pure and clock-free.
public struct IslandMachine: Sendable, Equatable {
    public var capture: IslandCapture
    public var elapsed: TimeInterval
    public var destination: IslandDestination
    public var showLatency: Bool
    public var reduceMotion: Bool
    public var appName: String?
    public var widened: Bool
    /// Capture kept while the hull is hidden (C25).
    public var underlying: IslandCapture
    /// Whether a dictation is kept in Dictations now (history on and the library open), which words the no-field
    /// announcement (add-dictation-history D13).
    public var savesToDictations = true
    private var lastPasteboardRejectionID: UUID?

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
        case .processing: "Writing"
        case .strike: "Inserted"
        case .fault: "Fault"
        case .hidden: "Hidden"
        }
    }

    @discardableResult
    public mutating func handle(_ event: IslandEvent) -> IslandStep {
        switch event {
        case .hotkey(let cold, let mic, let trusted, let name):
            appName = name
            if capture == .strike {
                return retargetListening()
            }
            if case .fault = capture {
                return enterListening(token: .none, announce: true)
            }
            if !mic {
                return enterFault(.microphone, token: .wingsLead, announcement: nil)
            }
            if !trusted {
                return enterFault(.accessibility, token: .wingsLead, announcement: nil)
            }
            if capture == .processing {
                return enterListening(token: .none, announce: false)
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
                return beginProcessing()
            }
            guard capture == .listening || capture == .warming else { return current(token: .none) }
            if over { return beginProcessing() }
            return beginStrike(latency: nil, app: appName)
        case .pasteDispatched(let latency, let name):
            if destination == .tray || capture == .fault(.noField) {
                return enterFault(.noField, token: .none, announcement: nil)
            }
            guard capture == .processing || capture == .listening || capture == .strike else {
                return current(token: .none)
            }
            appName = name ?? appName
            return beginStrike(latency: latency, app: appName)
        case .pasteFailed(let name):
            appName = name
            let said = IslandAnnouncer.couldNotType(app: name)
            return enterFault(.couldNotType, token: .none, announcement: said.text, priority: said.highPriority)
        case .held(let hold):
            return enterFault(.held(hold), token: .none, announcement: hold.notice.message, priority: true)
        case .noTextField:
            return enterFault(.noField, token: .none, announcement: nil, latencyFigure: false)
        case .cancel:
            guard capture == .listening || capture == .paused || capture == .warming else {
                return current(token: .none)
            }
            let said = IslandAnnouncer.cancelled
            destination = .empty
            return apply(
                .rest, token: shape(.retract), destination: .empty, announce: said.text, wings: (0, 0))
        case .nothingHeard:
            return enterFault(.heardNothing, token: .none, announcement: nil)
        case .microphoneLost:
            return enterFault(.microphone, token: .none, announcement: nil)
        case .modelFailed:
            return enterFault(.model, token: .none, announcement: nil)
        case .transcriptionFailed:
            return enterFault(.transcriptionFailed, token: .none, announcement: nil)
        case .noticeEnded:
            guard case .fault = capture else { return current(token: .none) }
            destination = .empty
            return apply(.rest, token: shape(.land), destination: .empty, announce: nil, wings: (0, 0))
        case .retry:
            return enterListening(token: .none, announce: true)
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
        case .recovered(let count):
            guard capture == .rest else { return current(token: .none) }
            return enterFault(.recovered, token: .none, announcement: IslandAnnouncer.recovered(count: count).text)
        case .personal(let message):
            guard capture == .rest else { return current(token: .none) }
            return enterFault(.personal, token: .none, announcement: message)
        case .focusTimedOut:
            guard capture == .listening || capture == .warming else { return current(token: .none) }
            destination = .unknown
            let said = IslandAnnouncer.listeningUnknown
            return current(token: .none, announcement: said.text, destination: .unknown)
        case .silence(let microphone):
            guard capture == .listening else { return current(token: .none) }
            destination = .noInput
            let said = IslandAnnouncer.noInput(microphone: microphone)
            return current(token: .quick, announcement: said.text, destination: .noInput)
        case .silenceCleared:
            guard destination == .noInput else { return current(token: .none) }
            let next: IslandDestination = elapsed >= 5 ? .timer : .field
            destination = next
            return current(token: .quick, destination: next)
        case .hide:
            underlying = capture == .hidden ? underlying : capture
            return apply(.hidden, token: .quick, destination: .empty, announce: nil, wings: (0, 0))
        case .show:
            let back = underlying
            return apply(back, token: .quick, destination: destination, announce: nil)
        case .holdFinished:
            guard capture == .strike else { return current(token: .none) }
            destination = .empty
            return apply(.rest, token: shape(.land), destination: .empty, announce: nil, wings: (0, 0))
        }
    }

    /// A refresh of the same failure must not reopen a dismissed notice.
    public mutating func showPasteboardRejection(id: UUID) -> IslandStep? {
        guard id != lastPasteboardRejectionID else { return nil }
        lastPasteboardRejectionID = id
        return enterFault(
            .pasteboardRejected, token: .none, announcement: FloatingBarNotice.pasteboardRejected.message,
            priority: true)
    }

    /// Commits the hotkey animation and flushes it before capture work (design.md D4).
    @MainActor public static func commitHotkey(flush: () -> Void = { CATransaction.flush() }, capture: () -> Void) {
        CATransaction.begin()
        CATransaction.commit()
        flush()
        capture()
    }

    private mutating func beginProcessing() -> IslandStep {
        let writing = IslandAnnouncer.writing
        let chamber = !reduceMotion
        let text: String? = reduceMotion ? "Writing" : nil
        return apply(
            .processing, token: .none, destination: destination == .pending ? .pending : destination,
            announce: writing.text, showsChamber: chamber, fullGold: reduceMotion, rightWing: text)
    }

    private mutating func beginStrike(latency: Double?, app: String?) -> IslandStep {
        destination = .figure
        var said: String?
        if showLatency, let latency, let app {
            said = IslandAnnouncer.inserted(app: app, seconds: latency).text
        }
        return apply(
            .strike, token: .none, destination: .figure, announce: said, latencyFigure: showLatency,
            showsChamber: !reduceMotion, fullGold: true)
    }

    private mutating func enterListening(token: IslandMotionToken, announce: Bool) -> IslandStep {
        destination = .pending
        elapsed = 0
        widened = false
        let said = announce ? IslandAnnouncer.listeningUnknown.text : nil
        return apply(.listening, token: token, destination: .pending, announce: said)
    }

    private mutating func retargetListening() -> IslandStep {
        destination = .pending
        return apply(.listening, token: shape(.morph), destination: .pending, announce: nil)
    }

    private mutating func enterFault(
        _ fault: IslandFault, token: IslandMotionToken, announcement: String?, priority: Bool = false,
        latencyFigure: Bool = false
    ) -> IslandStep {
        destination = .empty
        return apply(
            .fault(fault), token: shape(token), destination: .empty, announce: announcement, priority: priority,
            latencyFigure: latencyFigure)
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
        case .morph, .land, .retract, .wingsLead: return true
        case .none, .quick, .reduceMotionFade: return false
        }
    }

    private func wingPair(for capture: IslandCapture) -> (CGFloat, CGFloat) {
        switch capture {
        case .rest, .hidden:
            return (0, 0)
        case .warming, .listening, .paused, .processing, .strike, .fault:
            if elapsed >= 3_600 { return (HaloTokens.Island.wingMeeting, HaloTokens.Island.wingMeeting) }
            return (HaloTokens.Island.wingCapturing, HaloTokens.Island.wingCapturing)
        }
    }

    private mutating func apply(
        _ next: IslandCapture, token: IslandMotionToken, destination: IslandDestination, announce: String?,
        priority: Bool = false, latencyFigure: Bool = false, showsChamber: Bool = false, fullGold: Bool = false,
        rightWing: String? = nil, wings: (CGFloat, CGFloat)? = nil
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
            animatesPosition: move, animatesSize: move, animatesPath: move, showsChamber: showsChamber,
            fullGoldRibbon: fullGold, rightWingText: rightWing)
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
        IslandUtterance(text: FloatingBarNotice.recovered(count: count).message)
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
        return IslandUtterance(text: "Text inserted into \(app), \(shown) seconds")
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
