import Darwin
import Foundation
import Synchronization

/// Realtime-safe wake for a paused meter display link (add-notch-island design.md 12.3).
///
/// The audio sink signals on the closed→open gate edge; a utility waiter hops to the caller's
/// resume closure (typically main-actor `displayLink.isPaused = false`). Create the sink
/// receiver that calls `signal()` in a `nonisolated` context.
public final class MeterLinkWake: Sendable {
    private final class State: Sendable {
        let running = Mutex(false)
        let semaphore: semaphore_t

        init() {
            var sem: semaphore_t = 0
            let kr = semaphore_create(mach_task_self_, &sem, SYNC_POLICY_FIFO, 0)
            precondition(kr == KERN_SUCCESS, "semaphore_create failed")
            semaphore = sem
        }

        deinit {
            _ = semaphore_destroy(mach_task_self_, semaphore)
        }
    }

    private let state = State()

    public init() {}

    deinit {
        stop()
    }

    /// Realtime-safe: call only on the closed→open edge from the audio sink.
    public func signal() {
        _ = semaphore_signal(state.semaphore)
    }

    /// Starts a utility thread that waits on the semaphore and invokes `onWake`.
    public func start(onWake: @escaping @Sendable () -> Void) {
        state.running.withLock { $0 = true }
        // The thread keeps the semaphore alive while it waits. The owner can still stop it on deinit.
        Thread.detachNewThread { [state] in
            Thread.current.name = "halo.meter-link-wake"
            while state.running.withLock({ $0 }) {
                let kr = semaphore_wait(state.semaphore)
                if kr != KERN_SUCCESS { continue }
                guard state.running.withLock({ $0 }) else { return }
                onWake()
            }
        }
    }

    public func stop() {
        state.running.withLock { $0 = false }
        _ = semaphore_signal(state.semaphore)
    }
}
