/// A session's number inside the machine, counting from 1; the controller maps it to the
/// published `UUID`.
public typealias SessionNumber = Int

/// What the dictation key does when tapped (`dictation.keyBehavior`, D11).
public enum DictationKeyBehavior: String, Sendable, Codable, CaseIterable {
    /// Hold to talk, double-tap to lock.
    case hold
    /// Tap to start, tap again to stop.
    case tap
}

/// An input to the mode state machine (add-dictation design.md D5). `keyDown`, `keyUp` and
/// `otherKey` come from `KeyMapper`, with raw mach ticks the controller converts once; the
/// others come from the controller: `space`, `escape` and `pause` from the Carbon handler
/// (D4), the rest from the pipeline. The machine times everything with the `at:` argument of
/// `DictationMachine.handle(_:at:)`, never with the mach ticks.
public enum MachineInput: Sendable, Equatable {
    /// The dictation key, or the Control and Option chord (`chord` true), went down.
    case keyDown(at: UInt64, chord: Bool)
    /// The dictation key or chord was released (or reconciled as released).
    case keyUp(at: UInt64)
    /// A non-modifier key went down while the key or chord was held.
    case otherKey(at: UInt64)
    /// ⌘ or ⇧ joined the held Control and Option chord: a menu chord such as ⌃⌥⌘1 (add-notes-live-editing D15).
    case chordWidened(at: UInt64)
    /// The command key joined the hold, or was already down at the key-down (add-voice-commands D1).
    case commandJoined(at: UInt64)
    /// Space while Fn is held (the `fnSpace` Carbon hotkey).
    case space
    /// Esc (Carbon, session only).
    case escape
    /// The pause chord (Carbon, session only).
    case pause
    /// The Toggle Dictation chord, or Start or Stop Dictation in the menu.
    case toggle
    case finishComposer
    case cancelComposer(SessionNumber)
    /// The target read found a focused secure text field for this session.
    case secureFieldDetected(SessionNumber)
    /// The microphone went away during the session.
    case captureLost
    /// The 60-minute cap timer fired.
    case capReached
    /// The 30-minute pause expiry timer fired.
    case pauseExpired
    /// The Mac is going to sleep.
    case sleep
    /// A finishing session's result is in (transcribed and inserted, copied, held or failed).
    case settled(SessionNumber, DictationOutcome)
}

/// What the machine asks the controller to do, in order.
public enum MachineEffect: Sendable, Equatable {
    /// Start the prepared capture and the recording stream.
    case startCapture
    /// Prewarm the speech engine (one-way).
    case prewarm
    /// Begin a speech session with the stored language.
    case beginSession(SessionNumber, DictationMode)
    /// The session is a voice command from now on: its words are never dictation (add-voice-commands D2).
    case beginCommand(SessionNumber)
    /// Stop the audio unit and keep the session (D7).
    case pauseCapture(SessionNumber)
    /// Start the audio unit again into the same session.
    case resumeCapture(SessionNumber)
    /// Stop capture, drop the audio and cancel the speech session: nothing is kept.
    case cancel(SessionNumber)
    /// Stop capture if it runs and finish the speech session in the background; the
    /// transcript goes to the last-transcript slot flagged cancelled, never inserted.
    case cancelKeepingTranscript(SessionNumber)
    /// Stop capture and finish the speech session; insert the result (`holding` nil) or keep
    /// it for Paste Last with that reason. The controller then sends `settled`.
    case finish(SessionNumber, holding: HoldReason?)
    /// Publish a signal (D10).
    case signal(MachineSignal)
    /// Feed `capReached` after this much more listening; replaces an earlier timer.
    case scheduleCap(after: Duration)
    /// Feed `pauseExpired` after this long; replaces an earlier timer.
    case schedulePauseExpiry(after: Duration)
    /// Cancel the cap and pause expiry timers.
    case cancelTimers
}

/// The machine's side of `DictationSignal`: every `keyDown` gets exactly one `settled`.
public enum MachineSignal: Sendable, Equatable {
    case keyDown(SessionNumber)
    case settled(SessionNumber, DictationOutcome)
}

/// The session that is listening or paused.
public struct ActiveSession: Sendable, Equatable {
    public var id: SessionNumber
    public var mode: DictationMode
    public var isPaused: Bool
    /// Started by the Control and Option chord.
    public var startedByChord: Bool
    /// A voice command: a hold that the command key joined in its first second (add-voice-commands D1).
    public var isCommand = false

    public init(id: SessionNumber, mode: DictationMode, isPaused: Bool = false, startedByChord: Bool = false) {
        self.id = id
        self.mode = mode
        self.isPaused = isPaused
        self.startedByChord = startedByChord
    }
}

/// What the session keys and the published state are computed from.
public struct MachineSnapshot: Sendable, Equatable {
    public var active: ActiveSession?
    /// Sessions that stopped listening and wait for their result, in session order.
    public var finalizing: [SessionNumber]
    /// The dictation key itself (not the chord) is believed held.
    public var keyHeld: Bool

    public init(active: ActiveSession? = nil, finalizing: [SessionNumber] = [], keyHeld: Bool = false) {
        self.active = active
        self.finalizing = finalizing
        self.keyHeld = keyHeld
    }

    /// No session is listening, paused or finalizing.
    public var isIdle: Bool { active == nil && finalizing.isEmpty }
}

/// The pure mode state machine of D5: push-to-talk, double-tap and Fn+Space hands-free lock,
/// tap to toggle, pause, Esc, the caps, sleep and back-to-back sessions. It holds no clock;
/// every input carries its time as a `Duration` on one monotonic clock.
public struct DictationMachine: Sendable {
    public struct Configuration: Sendable, Equatable {
        public var keyBehavior: DictationKeyBehavior
        /// Space during an Fn hold locks hands-free.
        public var fnSpace: Bool
        public var minimumHold: Duration
        public var doubleTapWindow: Duration
        /// Listening time cap, paused time excluded.
        public var cap: Duration
        public var pauseExpiry: Duration
        /// How long after the key-down the command key can still make the hold a command.
        public var commandJoinWindow: Duration = .seconds(1)

        public init(
            keyBehavior: DictationKeyBehavior = .hold, fnSpace: Bool = true,
            minimumHold: Duration = .milliseconds(300), doubleTapWindow: Duration = .milliseconds(500),
            cap: Duration = .seconds(60 * 60), pauseExpiry: Duration = .seconds(30 * 60)
        ) {
            self.keyBehavior = keyBehavior
            self.fnSpace = fnSpace
            self.minimumHold = minimumHold
            self.doubleTapWindow = doubleTapWindow
            self.cap = cap
            self.pauseExpiry = pauseExpiry
        }
    }

    private struct Active {
        var session: ActiveSession
        var startedAt: Duration
        /// Listening time before the current listening stretch.
        var listened: Duration = .zero
        var stretchStart: Duration
        var pausedAt: Duration?

        func listenedTime(at time: Duration) -> Duration {
            session.isPaused ? listened : listened + (time - stretchStart)
        }
    }

    private struct Press {
        var chord: Bool
        /// The rest of this press is ignored (it locked or ended a session).
        var swallowed = false
    }

    public var configuration: Configuration
    private var active: Active?
    private var finalizing: [SessionNumber] = []
    private var press: Press?
    private var lastDiscardedTapUp: Duration?
    private var nextSession: SessionNumber = 1

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public var snapshot: MachineSnapshot {
        MachineSnapshot(
            active: active?.session, finalizing: finalizing, keyHeld: press.map { !$0.chord } ?? false)
    }

    public mutating func handle(_ input: MachineInput, at time: Duration) -> [MachineEffect] {
        switch input {
        case .keyDown(_, let chord): return keyDown(chord: chord, at: time)
        case .keyUp: return keyUp(at: time)
        case .otherKey: return otherKey(at: time)
        case .chordWidened: return chordWidened(at: time)
        case .commandJoined: return commandJoined(at: time)
        case .space: return space()
        case .escape: return escape(at: time)
        case .pause: return pause(at: time)
        case .toggle:
            if let active, active.session.mode != .pushToTalk { return finish(holding: nil) }
            return active == nil ? start(.toggle, chord: false, at: time) : []
        case .finishComposer:
            return active == nil ? [] : finish(holding: nil)
        case .cancelComposer(let id):
            if active?.session.id == id { return escape(at: time) }
            guard let index = finalizing.firstIndex(of: id) else { return [] }
            finalizing.remove(at: index)
            return [.cancelKeepingTranscript(id), .signal(.settled(id, .cancelled))]
        case .secureFieldDetected(let id):
            // A paused session ends too, so it journals nothing more (fix-secure-field-history).
            guard let active, active.session.id == id else { return [] }
            return drop(.cancel(id), outcome: .failed(.notInserted(.secureField, appName: nil)))
        case .captureLost:
            return active == nil ? [] : finish(holding: nil)
        case .capReached:
            guard let active, !active.session.isPaused, active.listenedTime(at: time) >= configuration.cap
            else { return [] }
            return finish(holding: nil)
        case .pauseExpired:
            guard let pausedAt = active?.pausedAt, time - pausedAt >= configuration.pauseExpiry else { return [] }
            return finish(holding: .pausedTooLong)
        case .sleep:
            if let active, active.session.isCommand { return drop(.cancel(active.session.id), outcome: .cancelled) }
            return active == nil ? [] : finish(holding: .interrupted)
        case .settled(let id, let outcome):
            guard let index = finalizing.firstIndex(of: id) else { return [] }
            finalizing.remove(at: index)
            return [.signal(.settled(id, outcome))]
        }
    }

    private mutating func keyDown(chord: Bool, at time: Duration) -> [MachineEffect] {
        press = Press(chord: chord)
        if let active {
            guard active.session.mode != .pushToTalk else { return [] }
            press?.swallowed = true
            return finish(holding: nil)
        }
        let locks =
            configuration.keyBehavior == .hold
            && lastDiscardedTapUp.map { time - $0 <= configuration.doubleTapWindow } == true
        return start(locks ? .handsFree : .pushToTalk, chord: chord, at: time)
    }

    private mutating func keyUp(at time: Duration) -> [MachineEffect] {
        let ended = press
        press = nil
        guard ended?.swallowed != true, var active, active.session.mode == .pushToTalk else { return [] }
        guard time - active.startedAt < configuration.minimumHold else { return finish(holding: nil) }
        // A short command is no tap: it neither toggles nor counts toward a double-tap.
        if active.session.isCommand { return drop(.cancel(active.session.id), outcome: .discarded) }
        if configuration.keyBehavior == .tap {
            active.session.mode = .toggle
            self.active = active
            return []
        }
        lastDiscardedTapUp = time
        return drop(.cancel(active.session.id), outcome: .discarded)
    }

    private mutating func otherKey(at time: Duration) -> [MachineEffect] {
        guard let active, active.session.mode == .pushToTalk, press?.swallowed != true else { return [] }
        guard
            active.session.isCommand || active.session.startedByChord
                || time - active.startedAt < configuration.minimumHold
        else { return [] }
        return drop(.cancel(active.session.id), outcome: .discarded)
    }

    /// A session this chord press started, push-to-talk or the hands-free one a double tap locked, is discarded
    /// when ⌘ or ⇧ joins within the minimum hold: the press was a menu chord. Later, as before, nothing changes.
    private mutating func chordWidened(at time: Duration) -> [MachineEffect] {
        // While the chord is held, a session it started is this press's: a new press ends any other first.
        guard let active, active.session.startedByChord, time - active.startedAt < configuration.minimumHold
        else { return [] }
        return drop(.cancel(active.session.id), outcome: .discarded)
    }

    private mutating func commandJoined(at time: Duration) -> [MachineEffect] {
        guard var active, active.session.mode == .pushToTalk, !active.session.isPaused, !active.session.isCommand,
            press?.swallowed == false, time - active.startedAt <= configuration.commandJoinWindow
        else { return [] }
        active.session.isCommand = true
        self.active = active
        return [.beginCommand(active.session.id)]
    }

    private mutating func space() -> [MachineEffect] {
        guard configuration.fnSpace, var active, active.session.mode == .pushToTalk,
            !active.session.startedByChord, !active.session.isCommand, let press, !press.chord, !press.swallowed
        else { return [] }
        active.session.mode = .handsFree
        self.active = active
        self.press?.swallowed = true
        return []
    }

    private mutating func escape(at time: Duration) -> [MachineEffect] {
        if let active {
            let id = active.session.id
            let keeps = time - active.startedAt >= configuration.minimumHold && !active.session.isCommand
            return drop(keeps ? .cancelKeepingTranscript(id) : .cancel(id), outcome: .cancelled)
        }
        let cancelled = finalizing
        finalizing = []
        return cancelled.flatMap { [.cancelKeepingTranscript($0), .signal(.settled($0, .cancelled))] }
    }

    private mutating func pause(at time: Duration) -> [MachineEffect] {
        guard var active, active.session.mode != .pushToTalk else { return [] }
        let id = active.session.id
        if active.session.isPaused {
            active.session.isPaused = false
            active.pausedAt = nil
            active.stretchStart = time
            self.active = active
            return [.cancelTimers, .resumeCapture(id), .scheduleCap(after: configuration.cap - active.listened)]
        }
        active.listened = active.listenedTime(at: time)
        active.session.isPaused = true
        active.pausedAt = time
        self.active = active
        return [.cancelTimers, .pauseCapture(id), .schedulePauseExpiry(after: configuration.pauseExpiry)]
    }

    private mutating func start(_ mode: DictationMode, chord: Bool, at time: Duration) -> [MachineEffect] {
        let id = nextSession
        nextSession += 1
        lastDiscardedTapUp = nil
        active = Active(
            session: ActiveSession(id: id, mode: mode, isPaused: false, startedByChord: chord),
            startedAt: time, stretchStart: time)
        return [
            .startCapture, .prewarm, .beginSession(id, mode), .signal(.keyDown(id)),
            .scheduleCap(after: configuration.cap),
        ]
    }

    /// Ends the active session's listening; its result arrives later as `settled`.
    private mutating func finish(holding reason: HoldReason?) -> [MachineEffect] {
        guard let id = active?.session.id else { return [] }
        active = nil
        finalizing.append(id)
        return [.cancelTimers, .finish(id, holding: reason)]
    }

    /// Ends the active session at once with `outcome`.
    private mutating func drop(_ effect: MachineEffect, outcome: DictationOutcome) -> [MachineEffect] {
        guard let id = active?.session.id else { return [] }
        active = nil
        return [.cancelTimers, effect, .signal(.settled(id, outcome))]
    }
}
