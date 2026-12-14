import Carbon.HIToolbox
import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Observation

/// The scripted loudness of the rehearsal bar (add-onboarding-shortcuts D5, D6), shared by the demonstration and the
/// practice, so a hold fills and moves the hourglass without a microphone. From its start it rises above the bar's
/// -60 dBFS floor at once and reaches the drift within 80 ms, then drifts between -30 and -18 dBFS on the practice
/// clock. Paused time is excluded, so the level freezes while paused.
struct PracticeLevel: Equatable {
    static let attack: Duration = .milliseconds(80)
    /// One drift cycle, in seconds.
    static let period = 1.3
    static let center = -24.0
    static let swing = 6.0

    /// Listening time before the current stretch.
    private var listened: Duration = .zero
    /// When the current listening stretch began; nil while paused.
    private var stretchStart: Duration?

    init(at time: Duration) {
        stretchStart = time
    }

    var isPaused: Bool { stretchStart == nil }

    mutating func pause(at time: Duration) {
        guard let stretchStart else { return }
        listened += time - stretchStart
        self.stretchStart = nil
    }

    mutating func resume(at time: Duration) {
        guard stretchStart == nil else { return }
        stretchStart = time
    }

    /// Listening time so far, paused time excluded.
    func listened(at time: Duration) -> Duration {
        listened + (stretchStart.map { time - $0 } ?? .zero)
    }

    func dBFS(at time: Duration) -> Double {
        let elapsed = Self.seconds(listened(at: time))
        let attack = Self.seconds(Self.attack)
        guard elapsed < attack else { return Self.drift(elapsed) }
        let floor = FloatingBarMotion.loudnessFloorDBFS
        return floor + (Self.drift(attack) - floor) * elapsed / attack
    }

    private static func drift(_ seconds: Double) -> Double {
        center + swing * sin(2 * .pi * seconds / period)
    }

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// The Shortcuts step's demonstration script (add-onboarding-shortcuts D6): hold to talk, then double-tap to lock,
/// or for tap behavior one tap to start and one to stop. Each phase says whether it enters with the bar's motion or,
/// under Reduce Motion, as a still joined by the 120 ms opacity change.
enum ShortcutsDemo {
    enum Transition: Equatable { case motion, fade }

    struct Step: Equatable {
        let phase: ShortcutsDemoPhase
        let transition: Transition
    }

    static func script(behavior: DictationKeyBehavior, reduceMotion: Bool) -> [Step] {
        let phases: [ShortcutsDemoPhase] =
            switch behavior {
            case .hold: ShortcutsDemoPhase.allCases
            case .tap: [.firstTap, .locked, .stopTap, .lockWriting, .lockReady]
            }
        return phases.map { Step(phase: $0, transition: reduceMotion ? .fade : .motion) }
    }
}

/// The Shortcuts step's practice (add-onboarding-shortcuts D5, D6): the window's key events, read by
/// `PracticeKeyReader`, go through a `KeyMapper` and a `DictationMachine` built from the stored settings, and the
/// machine's effects drive the rehearsal bar instead of capture and speech. It plays the demonstration on the same
/// clock, marks rows practiced, and lights the caps of a held chord. No I/O: it never starts the microphone, opens a
/// speech session, writes a dictation, pastes or touches the clipboard. Row ids are the shortcut sheet's.
@MainActor @Observable final class ShortcutPractice {
    /// How long the practice bar writes before ready (D5).
    static let writing: Duration = .milliseconds(400)
    /// How long ready holds before the bar hides: the demonstration's ready phase.
    static let ready: Duration = .seconds(ShortcutsDemoPhase.holdReady.duration)
    /// How long a condition caption stays emphasized after a press with nothing to act on (D5).
    static let emphasis: Duration = .seconds(1)

    /// Dictation keys physically down in the window (D3), whatever key is chosen.
    private(set) var keysDown: Set<DictationKey> = []
    /// Sheet row ids whose caps are lit: a held practice chord, and `hold` while the dictation key is held.
    private(set) var chordsDown: Set<String> = []
    private(set) var practiced: Set<String> = []
    private(set) var emphasized: Set<String> = []
    /// The demonstration's phase while it plays.
    private(set) var demo: ShortcutsDemoPhase?
    /// The rehearsal bar, for the demonstration and the practice alike.
    private(set) var bar = FloatingBarModel.hidden
    /// Reduce Motion: demo phases fade, and the writing bar shows no streak.
    var reduceMotion: Bool

    /// Called once per row when it becomes practiced, for the VoiceOver announcement (D16).
    @ObservationIgnored var onPracticed: (@MainActor (String) -> Void)?

    @ObservationIgnored private var settings: DictationSettings
    @ObservationIgnored private var chords: [ShortcutAction: SessionHotkey]
    @ObservationIgnored private let voiceOver: @MainActor () -> Bool
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let elapsed: () -> Duration
    @ObservationIgnored private let date: @MainActor () -> Date

    @ObservationIgnored private var mapper: KeyMapper
    @ObservationIgnored private var machine: DictationMachine
    /// The session the bar shows; nil while the bar is hidden or shows the demonstration.
    @ObservationIgnored private var barSession: SessionNumber?
    @ObservationIgnored private var sessionLevel: PracticeLevel?
    @ObservationIgnored private var demoLevel: PracticeLevel?
    /// Sessions the dictation key started (tap behavior marks the first row when one finishes).
    @ObservationIgnored private var keyStarted: Set<SessionNumber> = []
    /// The practice chord held: its row, key code and Carbon modifiers.
    @ObservationIgnored private var heldChord: (row: String, keyCode: CGKeyCode, modifiers: UInt32)?
    @ObservationIgnored private var demoTask: Task<Void, Never>?
    @ObservationIgnored private var finishTasks: [SessionNumber: Task<Void, Never>] = [:]
    @ObservationIgnored private var emphasisTasks: [String: Task<Void, Never>] = [:]

    init(
        settings: DictationSettings,
        lookup: ShortcutLookup,
        voiceOver: @escaping @MainActor () -> Bool,
        reduceMotion: Bool = false,
        clock: any Clock<Duration> = ContinuousClock(),
        date: @escaping @MainActor () -> Date = Date.init
    ) {
        self.settings = settings
        chords = Self.recordedChords(lookup)
        self.voiceOver = voiceOver
        self.reduceMotion = reduceMotion
        self.clock = clock
        self.date = date
        elapsed = clock.stopwatch()
        mapper = Self.mapper(settings, voiceOver: voiceOver())
        machine = DictationMachine(configuration: Self.configuration(settings))
    }

    isolated deinit {
        demoTask?.cancel()
        for task in finishTasks.values { task.cancel() }
        for task in emphasisTasks.values { task.cancel() }
    }

    // MARK: Level

    /// The bar's level in dBFS: the demonstration's or the practice session's envelope, else stopped.
    func level() -> Double {
        let now = elapsed()
        if let demoLevel { return demoLevel.dBFS(at: now) }
        return sessionLevel?.dBFS(at: now) ?? FloatingBarMotion.stoppedLevelDBFS
    }

    // MARK: Keys

    /// Feeds one key event of the onboarding window. Returns whether it is consumed: a matched practice chord, so
    /// Control-Command-C never reaches the Edit menu. A dictation key going down or a matched chord stops the
    /// demonstration and hands the bar to the practice.
    func handle(_ read: PracticeKeyReader) -> Bool {
        let wasDown = keysDown
        keysDown = Set(read.keysDown)
        let match = read.kind == .keyDown ? self.match(read.pressed) : nil
        if !keysDown.subtracting(wasDown).isEmpty || match != nil { stopDemo() }

        switch read.kind {
        case .flagsChanged:
            if let held = heldChord, read.carbonModifiers & held.modifiers != held.modifiers { heldChord = nil }
            if case .input(let input) = mapper.map(read.keyEvent) { apply(input) }
        case .keyDown:
            if let match {
                if match.input != .space, let pressed = read.pressed {
                    heldChord = (match.row, read.keyCode, Self.withoutFn(pressed).carbonModifiers)
                }
                if !read.isRepeat { press(match.row, match.input) }
            } else if case .input(let input) = mapper.map(read.keyEvent) {
                apply(input)
            }
        case .keyUp:
            if heldChord?.keyCode == read.keyCode { heldChord = nil }
        }
        updateChordsDown()
        return match != nil
    }

    // MARK: Demonstration (D6)

    /// Plays the demonstration from the start: on entry and on Replay.
    func playDemo() {
        stop()
        let steps = ShortcutsDemo.script(behavior: settings.keyBehavior, reduceMotion: reduceMotion)
        demoTask = Task { [weak self, clock] in
            for step in steps {
                guard !Task.isCancelled else { return }
                self?.show(step.phase)
                do { try await clock.sleep(for: .seconds(step.phase.duration)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.stopDemo()
        }
    }

    private func show(_ phase: ShortcutsDemoPhase) {
        let now = elapsed()
        let wasListening = if case .listening = demo?.barKind { true } else { false }
        demo = phase
        var next = FloatingBarModel(kind: phase.barKind, reduceMotion: reduceMotion)
        switch phase.barKind {
        case .listening:
            if !wasListening || demoLevel == nil {
                demoLevel = PracticeLevel(at: now)
                next.startedAt = date()
            } else {
                next.startedAt = bar.startedAt
            }
            next.fill = FloatingBarReducer.fillFraction(level())
        case .writing:
            next.fill = bar.fill
            next.showStreak = !reduceMotion
            demoLevel = nil
        case .ready:
            next.fill = FloatingBarMotion.lowerLobeFraction
            demoLevel = nil
        default:
            demoLevel = nil
        }
        bar = next
    }

    private func stopDemo() {
        demoTask?.cancel()
        demoTask = nil
        guard demo != nil else { return }
        demo = nil
        demoLevel = nil
        bar = FloatingBarModel(reduceMotion: reduceMotion)
    }

    // MARK: Settings

    /// Takes the stored settings and the recorded shortcuts again: after a card is chosen, a recorder saves, or
    /// Halo becomes active. A row whose chord changed loses its practiced mark; a changed key or behavior clears
    /// the hold and lock rows and ends any practice session.
    func reload(lookup: ShortcutLookup, settings: DictationSettings) {
        let nextChords = Self.recordedChords(lookup)
        for action in ShortcutAction.allCases where chords[action] != nextChords[action] {
            practiced.remove(action.rawValue)
        }
        chords = nextChords
        self.settings = settings
        let configuration = Self.configuration(settings)
        if settings.key != mapper.key || configuration.keyBehavior != machine.configuration.keyBehavior {
            practiced.subtract(["hold", "lock"])
        }
        let next = Self.mapper(settings, voiceOver: voiceOver())
        if next.key != mapper.key || next.controlOption != mapper.controlOption
            || next.voiceOverRunning != mapper.voiceOverRunning || configuration != machine.configuration
        {
            endSession()
            mapper = next
            machine = DictationMachine(configuration: configuration)
        }
    }

    /// Leaving the step or the window resigning key: ends any session and the demonstration, and clears the held
    /// keys. Practiced marks stay.
    func stop() {
        stopDemo()
        endSession()
        mapper = Self.mapper(settings, voiceOver: voiceOver())
        machine = DictationMachine(configuration: Self.configuration(settings))
        keysDown = []
        heldChord = nil
        for task in emphasisTasks.values { task.cancel() }
        emphasisTasks = [:]
        emphasized = []
        updateChordsDown()
    }

    // MARK: Practice (D5)

    /// The practice chord `hotkey` presses: Esc, Fn + Space (when on), or a recorded chord matched by its Carbon
    /// key code and modifiers (a recorded chord never carries Fn). Paste Last and Copy Last feed no input.
    private func match(_ hotkey: SessionHotkey?) -> (row: String, input: MachineInput?)? {
        guard let hotkey else { return nil }
        if hotkey == .escape { return ("cancel", .escape) }
        if hotkey == .fnSpace { return machine.configuration.fnSpace ? ("lock", .space) : nil }
        let plain = Self.withoutFn(hotkey)
        let actions: [(ShortcutAction, MachineInput?)] = [
            (.pauseDictation, .pause), (.toggleDictation, .toggle), (.pasteLastTranscript, nil),
            (.copyLastTranscript, nil),
        ]
        for (action, input) in actions where chords[action] == plain {
            return (action.rawValue, input)
        }
        return nil
    }

    private func press(_ row: String, _ input: MachineInput?) {
        guard let input else {
            markPracticed(row)
            return
        }
        let effects = apply(input)
        if (input == .pause || input == .escape) && effects.isEmpty { emphasize(row) }
    }

    @discardableResult
    private func apply(_ input: MachineInput) -> [MachineEffect] {
        let before = machine.snapshot.active
        let now = elapsed()
        let effects = machine.handle(input, at: now)
        for effect in effects {
            switch effect {
            case .beginSession(let id, _):
                barSession = id
                sessionLevel = PracticeLevel(at: now)
                if case .keyDown = input { keyStarted.insert(id) }
            case .pauseCapture, .resumeCapture:
                if case .pauseCapture = effect { sessionLevel?.pause(at: now) } else { sessionLevel?.resume(at: now) }
                if input == .pause { markPracticed("pauseDictation") }
            case .finish(let id, _):
                let mode = before?.id == id ? before?.mode : nil
                switch settings.keyBehavior {
                case .hold: if mode == .pushToTalk { markPracticed("hold") }
                case .tap: if keyStarted.contains(id) { markPracticed("hold") }
                }
                keyStarted.remove(id)
                showWriting(id, labeled: mode != .pushToTalk)
            case .cancel(let id), .cancelKeepingTranscript(let id):
                if input == .escape { markPracticed("cancel") }
                keyStarted.remove(id)
                finishTasks.removeValue(forKey: id)?.cancel()
                if barSession == id { hideBar() }
            default:
                break
            }
        }
        if let active = machine.snapshot.active, active.id == barSession {
            if active.mode == .handsFree, before?.id != active.id || before?.mode != .handsFree {
                markPracticed("lock")
            }
            showListening(active)
        }
        return effects
    }

    /// The bar for the active session: narrow listening for push-to-talk, labeled for toggle and hands-free,
    /// paused with the timer frozen. Redrawn only when its kind changes, so the timer's start stays put.
    private func showListening(_ active: ActiveSession) {
        let labeled = active.mode != .pushToTalk
        let kind: FloatingBarKind = active.isPaused ? .paused(labeled: labeled) : .listening(labeled: labeled)
        guard bar.kind != kind else { return }
        let now = elapsed()
        let listened = PracticeLevel.seconds(sessionLevel?.listened(at: now) ?? .zero)
        var next = FloatingBarModel(kind: kind, reduceMotion: reduceMotion)
        next.fill = active.isPaused ? bar.fill : FloatingBarReducer.fillFraction(level())
        if active.isPaused {
            next.frozenElapsed = listened
        } else {
            next.startedAt = date().addingTimeInterval(-listened)
        }
        bar = next
    }

    /// Writing for 400 ms, then `settled` fed back and ready, then hidden (D5). A newer session takes the bar.
    private func showWriting(_ id: SessionNumber, labeled: Bool) {
        barSession = id
        sessionLevel = nil
        bar = FloatingBarModel(
            kind: .writing(labeled: labeled), fill: bar.fill, showStreak: !reduceMotion, reduceMotion: reduceMotion)
        finishTasks[id] = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.writing) } catch { return }
            guard let self else { return }
            self.apply(.settled(id, .inserted(.verified)))
            if self.barSession == id {
                self.bar = FloatingBarModel(
                    kind: .ready(labeled: labeled), fill: FloatingBarMotion.lowerLobeFraction,
                    reduceMotion: self.reduceMotion)
            }
            do { try await clock.sleep(for: Self.ready) } catch { return }
            if self.barSession == id { self.hideBar() }
            self.finishTasks[id] = nil
        }
    }

    private func hideBar() {
        barSession = nil
        sessionLevel = nil
        bar = FloatingBarModel(reduceMotion: reduceMotion)
    }

    /// Drops any session and pending result without effects: the bar hides.
    private func endSession() {
        for task in finishTasks.values { task.cancel() }
        finishTasks = [:]
        keyStarted = []
        if barSession != nil { hideBar() }
    }

    private func markPracticed(_ row: String) {
        guard practiced.insert(row).inserted else { return }
        HaloLog.app.notice("onboarding shortcuts practiced action=\(row, privacy: .public)")
        onPracticed?(row)
    }

    /// The row's condition caption steps up to ink for a second (D5).
    private func emphasize(_ row: String) {
        emphasized.insert(row)
        emphasisTasks[row]?.cancel()
        emphasisTasks[row] = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.emphasis) } catch { return }
            self?.emphasized.remove(row)
            self?.emphasisTasks[row] = nil
        }
    }

    private func updateChordsDown() {
        var rows: Set<String> = []
        if let heldChord { rows.insert(heldChord.row) }
        if mapper.isHeld { rows.insert("hold") }
        if chordsDown != rows { chordsDown = rows }
    }

    private static func withoutFn(_ hotkey: SessionHotkey) -> SessionHotkey {
        let fn = UInt32(kEventKeyModifierFnMask)
        return SessionHotkey(keyCode: hotkey.keyCode, carbonModifiers: hotkey.carbonModifiers & ~fn)
    }

    private static func recordedChords(_ lookup: ShortcutLookup) -> [ShortcutAction: SessionHotkey] {
        ShortcutAction.allCases.reduce(into: [:]) { chords, action in chords[action] = lookup.chord(action) }
    }

    private static func mapper(_ settings: DictationSettings, voiceOver: Bool) -> KeyMapper {
        KeyMapper(key: settings.key, controlOption: settings.controlOption, voiceOverRunning: voiceOver)
    }

    private static func configuration(_ settings: DictationSettings) -> DictationMachine.Configuration {
        DictationMachine.Configuration(keyBehavior: settings.keyBehavior, fnSpace: settings.keySpace)
    }
}
