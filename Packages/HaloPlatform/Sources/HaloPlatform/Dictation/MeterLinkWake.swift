import Darwin
import Foundation
import Synchronization

/// Realtime-safe wake for a paused meter display link (add-notch-island design.md 12.3).
///
/// The audio sink signals on the closed→open gate edge; a utility waiter hops to the caller's
/// resume closure (typically main-actor `displayLink.isPaused = false`). Create the sink
/// receiver that calls `signal()` in a `nonisolated` context.
public final class MeterLinkWake: Sendable {
    private struct State: Sendable {
        var running = false
        var semaphore: semaphore_t = 0
    }

    private let state: Mutex<State>

    public init() {
        var sem: semaphore_t = 0
        let kr = semaphore_create(mach_task_self_, &sem, SYNC_POLICY_FIFO, 0)
        precondition(kr == KERN_SUCCESS, "semaphore_create failed")
        state = Mutex(State(running: false, semaphore: sem))
    }

    deinit {
        let sem = state.withLock { state -> semaphore_t in
            state.running = false
            return state.semaphore
        }
        _ = semaphore_signal(sem)
        _ = semaphore_destroy(mach_task_self_, sem)
    }

    /// Realtime-safe: call only on the closed→open edge from the audio sink.
    public func signal() {
        let sem = state.withLock { $0.semaphore }
        _ = semaphore_signal(sem)
    }

    /// Starts a utility thread that waits on the semaphore and invokes `onWake`.
    public func start(onWake: @escaping @Sendable () -> Void) {
        let sem = state.withLock { state -> semaphore_t in
            state.running = true
            return state.semaphore
        }
        Thread.detachNewThread { [weak self] in
            Thread.current.name = "halo.meter-link-wake"
            while true {
                guard let self else { return }
                guard self.state.withLock({ $0.running }) else { return }
                let kr = semaphore_wait(sem)
                if kr != KERN_SUCCESS { continue }
                guard self.state.withLock({ $0.running }) else { return }
                onWake()
            }
        }
    }

    public func stop() {
        let sem = state.withLock { state -> semaphore_t in
            state.running = false
            return state.semaphore
        }
        _ = semaphore_signal(sem)
    }
}
