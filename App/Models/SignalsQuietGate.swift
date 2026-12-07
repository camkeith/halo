import Foundation
import HaloPlatform

/// Whether background model work must wait (add-model-self-test D7), shaped like the dictation guard: `isHeld` reads
/// it now and `heldChanges` reports each change. One consumer reads `heldChanges`.
struct QuietGate {
    var isHeld: @MainActor () -> Bool
    var heldChanges: AsyncStream<Bool>

    /// A gate that is never held (the Debug probe, and Try it before onboarding binds it).
    static func alwaysOpen() -> QuietGate {
        QuietGate(isHeld: { false }, heldChanges: AsyncStream { $0.finish() })
    }
}

/// The dictation guard's rule over `DictationController.signals()` (add-model-self-test D7): held from a session's
/// `keyDown` until `holdOver` after its `settled`, and with sessions overlapping, until the last one settles.
/// Temporary: when `add-llm-service` merges, the lead binds `QuietGate` to `ResourceCoordinator.isGuardHeld` and its
/// guard stream (the app's one `DictationGuard`) and deletes this adapter; `ModelSelfTests` does not change.
@MainActor final class SignalsQuietGate {
    private(set) var isHeld = false
    private var open: Set<UUID> = []
    private var release: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private let continuation: AsyncStream<Bool>.Continuation
    private let holdOver: Duration
    private let clock: any Clock<Duration>
    private let stream: AsyncStream<Bool>

    /// The gate over this adapter; its stream has one consumer, so take it once.
    var gate: QuietGate {
        QuietGate(isHeld: { [weak self] in self?.isHeld ?? false }, heldChanges: stream)
    }

    init(
        signals: AsyncStream<DictationSignal>, holdOver: Duration = .seconds(1),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        self.stream = stream
        self.continuation = continuation
        self.holdOver = holdOver
        self.clock = clock
        listener = Task { [weak self] in
            for await signal in signals {
                guard let self else { return }
                self.receive(signal)
            }
        }
    }

    isolated deinit {
        listener?.cancel()
        release?.cancel()
        continuation.finish()
    }

    func receive(_ signal: DictationSignal) {
        switch signal {
        case .keyDown(let sessionID, _):
            open.insert(sessionID)
            release?.cancel()
            release = nil
            set(true)
        case .settled(let sessionID, _, _, _, _):
            open.remove(sessionID)
            guard open.isEmpty, isHeld, release == nil else { return }
            release = Task { [weak self, clock, holdOver] in
                try? await clock.sleep(for: holdOver)
                guard !Task.isCancelled, let self else { return }
                self.release = nil
                if self.open.isEmpty { self.set(false) }
            }
        }
    }

    private func set(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        continuation.yield(held)
    }
}
