import AppKit
import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Observation

/// What the Any app step reads from the global dictation (add-dictation design.md D10, D12): the one observable
/// state, the target app read at key-down, the delivery evidence and the signals. Tests pass a fake.
struct AnywhereSource {
    var state: @MainActor () -> DictationState
    var targetApp: @MainActor () -> FrontmostApp?
    var backgroundDelivery: @MainActor () -> BackgroundDelivery
    var signals: @MainActor () -> AsyncStream<DictationSignal>

    @MainActor static func live(_ controller: DictationController) -> AnywhereSource {
        AnywhereSource(
            state: { controller.state }, targetApp: { controller.target?.app },
            backgroundDelivery: { controller.backgroundDelivery }, signals: { controller.signals() })
    }
}

/// The Any app step's phase reducer (add-dictation design.md D12): it follows the global dictation's state and
/// signals and listens for no keys itself. A session shows as listening and writing from the state; its settled
/// signal becomes the outcome the step keeps: typed with the hallmark, copied, or a message. While the step shows,
/// a check every second turns ready into not noticed after Halo has been inactive for 15 s in total during the
/// step and no key event of any kind has arrived from another app (D3 "Delivery evidence").
@MainActor @Observable final class AnywhereStep {
    /// What the step proved, for the Complete row.
    enum Result: Equatable {
        /// Typed into another app; the fastest measured end of speech to insertion, nil when none was measured.
        case tested(seconds: Double?)
        case copied
    }

    /// Halo's inactive time during the step after which a silent listener reads as not noticed.
    static let notNoticedAfter: TimeInterval = 15

    private(set) var result: Result?
    private var outcome = AnywherePhase.ready
    private var elapsed = 0.0
    /// The session between its key-down and its settled signal, so the step never flashes its old outcome.
    private var awaiting: UUID?

    @ObservationIgnored private let source: AnywhereSource
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let ownPID: pid_t
    @ObservationIgnored private let hotkeyReady: @MainActor () -> Bool
    @ObservationIgnored private var inactive = InactiveTime()
    @ObservationIgnored private var listenedFor: (() -> Duration)?
    @ObservationIgnored private var signalsTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?

    init(
        source: AnywhereSource, clock: any Clock<Duration>, now: @escaping @MainActor () -> Date, ownPID: pid_t,
        hotkeyReady: @escaping @MainActor () -> Bool
    ) {
        self.source = source
        self.clock = clock
        self.now = now
        self.ownPID = ownPID
        self.hotkeyReady = hotkeyReady
    }

    isolated deinit {
        for task in [signalsTask, checkTask, tickTask] { task?.cancel() }
    }

    /// The phase before the model's permission and engine checks: listening and writing from the state, else the
    /// kept outcome.
    var phase: AnywherePhase {
        switch source.state() {
        case .listening, .paused: .listening(app: source.targetApp()?.name, elapsed: elapsed)
        case .finalizing: .writing
        case .idle, .inserted, .failed: awaiting == nil ? outcome : .writing
        }
    }

    // MARK: Lifecycle

    /// The step shows: inactive time counts from now, the signals are followed and the check runs every second.
    func enter(active: Bool) {
        inactive.reset(at: now(), active: active)
        if signalsTask == nil {
            let signals = source.signals()
            signalsTask = Task { [weak self] in
                for await signal in signals { self?.handle(signal) }
            }
        }
        if checkTask == nil {
            checkTask = Task { [weak self, clock] in
                while !Task.isCancelled {
                    try? await clock.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    self?.check()
                }
            }
        }
    }

    /// The step was left or the window stopped showing: nothing runs.
    func leave() {
        for task in [signalsTask, checkTask, tickTask] { task?.cancel() }
        signalsTask = nil
        checkTask = nil
        tickTask = nil
        awaiting = nil
    }

    func activeChanged(_ active: Bool) {
        if active { inactive.becomeActive(at: now()) } else { inactive.resignActive(at: now()) }
    }

    /// Try Again: back to ready.
    func tryAgain() {
        outcome = .ready
    }

    /// Ready becomes not noticed after 15 s of inactive time with no delivery; a delivery brings ready back.
    func check() {
        let delivered = source.backgroundDelivery() == .seen
        switch outcome {
        case .ready:
            guard awaiting == nil, hotkeyReady(), !delivered, inactive.seconds(at: now()) >= Self.notNoticedAfter
            else { return }
            outcome = .notNoticed
        case .notNoticed:
            if delivered { outcome = .ready }
        default:
            break
        }
    }

    // MARK: Signals

    private func handle(_ signal: DictationSignal) {
        switch signal {
        case .keyDown(let id, _):
            awaiting = id
            elapsed = 0
            listenedFor = clock.stopwatch()
            startTicking()
        case .settled(let id, let outcome, let milliseconds, let engine, let cleanupModel):
            if awaiting == id {
                awaiting = nil
                tickTask?.cancel()
                tickTask = nil
            }
            settle(outcome, milliseconds: milliseconds, engine: engine, cleanupModel: cleanupModel)
        }
    }

    /// The listening timer, in tenths, while a session listens.
    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self, clock] in
            while !Task.isCancelled {
                try? await clock.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, let listenedFor else { return }
                elapsed = Self.seconds(listenedFor())
            }
        }
    }

    /// The settled signal runs after the controller's state already shows the outcome, so the inserted app's name
    /// comes from the state, with the key-down target as the fallback. The hallmark names the cleanup model when its
    /// output was inserted (add-dictation-cleanup D15).
    private func settle(
        _ settled: DictationOutcome, milliseconds: Int?, engine: SpeechEngineID?, cleanupModel: String?
    ) {
        let target = source.targetApp()
        if target?.pid == ownPID, settled != .cancelled, settled != .discarded, settled != .command {
            outcome = .message(.ownWindow)
            return
        }
        switch settled {
        case .inserted(let verification):
            var app = target?.name
            if case .inserted(_, let name?) = source.state() { app = name }
            let seconds = milliseconds.map { Double($0) / 1_000 }
            let model = cleanupModel.flatMap { id in ModelRegistry.all.first { $0.id == id }?.displayName }
            let hallmark = seconds.flatMap { seconds in
                engine.map { TryPhase.hallmark(engine: $0.displayName, cleanup: model, seconds: seconds) }
            }
            outcome = .typed(app: app ?? "the app", verified: verification == .verified, hallmark: hallmark)
            if case .tested(let fastest?) = result {
                result = .tested(seconds: seconds.map { min(fastest, $0) } ?? fastest)
            } else {
                result = .tested(seconds: seconds)
            }
        case .failed(.copiedInstead(let reason, let name)):
            let app = name ?? target?.name ?? "the app"
            switch reason {
            case .typingOff:
                outcome = .copied(app: app)
                if result == nil { result = .copied }
            case .appNotAllowed: outcome = .message(.appNotAllowed(app: app))
            case .noTextField: outcome = .message(.noTextField)
            case .couldNotType: outcome = .message(.couldNotType)
            }
        case .failed(.notInserted(let reason, _)):
            switch reason {
            case .secureField: outcome = .message(.secureField)
            case .focusChanged: outcome = .message(.focusChanged)
            case .pausedTooLong: outcome = .message(.pausedTooLong)
            case .interrupted: outcome = .message(.interrupted)
            case .pasteboardRejected: outcome = .message(.pasteboardRejected)
            case .quitting: outcome = .message(.quitting)
            }
        case .failed(.nothingHeard): outcome = .message(.nothingHeard)
        case .failed(.transcriptionFailed): outcome = .message(.transcriptionFailed)
        case .failed(.microphoneUnavailable): outcome = .message(.microphoneUnavailable)
        case .failed(.noSpeechEngine): outcome = .message(.noEngine)
        case .discarded: outcome = .message(.tooShort)
        case .cancelled, .command: outcome = .ready
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
