import ApplicationServices
import Foundation
import Synchronization

/// Island AX results: value or unknown (add-notch-island D14). Never an error path.
public enum AXReadResult<Value: Sendable>: Sendable, Equatable where Value: Equatable {
    case value(Value)
    case unknown
}

/// Full-screen probe for hover open policy (R10, D14).
public enum FullScreenRead: Sendable, Equatable {
    case fullScreen
    case windowed
    case unknown
}

/// Clock used to enforce the 0.1 s wall deadline (injectable in tests).
public protocol AXReaderClock: Sendable {
    func now() -> ContinuousClock.Instant
    func sleep(until deadline: ContinuousClock.Instant) async
}

public struct SystemAXReaderClock: AXReaderClock {
    public init() {}
    public func now() -> ContinuousClock.Instant { ContinuousClock.now }
    public func sleep(until deadline: ContinuousClock.Instant) async {
        try? await Task.sleep(until: deadline, clock: .continuous)
    }
}

/// Deadline / in-flight policy for island AX reads (D14 review 2).
///
/// Live IPC lives behind `perform`; this type owns the 0.1 s wall-clock deadline and the
/// "app still past deadline → unknown at once" rule. Messaging timeout on each element is
/// the performer's job; never set the system-wide timeout here.
public final class AXReaderPolicy: Sendable {
    public static let deadline: Duration = .milliseconds(100)

    private struct State: Sendable {
        var blockedUntil: [pid_t: ContinuousClock.Instant] = [:]
    }

    private let clock: any AXReaderClock
    private let state = Mutex(State())

    public init(clock: any AXReaderClock = SystemAXReaderClock()) {
        self.clock = clock
    }

    public func read<Value: Sendable & Equatable>(
        pid: pid_t,
        perform: @escaping @Sendable () async -> Value?
    ) async -> AXReadResult<Value> {
        let start = clock.now()
        let blocked = state.withLock { state -> Bool in
            if let until = state.blockedUntil[pid], start < until {
                return true
            }
            state.blockedUntil[pid] = start.advanced(by: Self.deadline)
            return false
        }
        if blocked { return .unknown }

        let deadline = start.advanced(by: Self.deadline)
        let result: Value? = await withTaskGroup(of: Value?.self) { group in
            group.addTask { await perform() }
            group.addTask { [clock] in
                await clock.sleep(until: deadline)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? nil
        }

        let finished = clock.now()
        if finished >= deadline {
            return .unknown
        }
        _ = state.withLock { state -> Bool in
            state.blockedUntil.removeValue(forKey: pid)
            return true
        }
        if let result { return .value(result) }
        return .unknown
    }
}

/// One serial thread for island AX reads (D14 review 2). Not the Swift cooperative pool.
public final class AXSerialThread: Sendable {
    public static let name = "halo.ax-reader"

    private final class Box: Sendable {
        let jobs = Mutex<[(@Sendable () -> Void)]>([])
        let semaphore = DispatchSemaphore(value: 0)
        let stopped = Mutex(false)
    }

    private let box = Box()

    public init() {
        let box = self.box
        Thread.detachNewThread {
            Thread.current.name = Self.name
            while true {
                box.semaphore.wait()
                if box.stopped.withLock({ $0 }) { return }
                let job = box.jobs.withLock { jobs -> (@Sendable () -> Void)? in
                    jobs.isEmpty ? nil : jobs.removeFirst()
                }
                job?()
            }
        }
    }

    deinit {
        box.stopped.withLock { $0 = true }
        box.semaphore.signal()
    }

    public func enqueue(_ body: @escaping @Sendable () -> Void) {
        box.jobs.withLock { $0.append(body) }
        box.semaphore.signal()
    }
}

/// Resumes a continuation at most once, from the AX thread or the deadline timer.
private final class ResumeOnce<Value: Sendable>: Sendable {
    private let state: Mutex<CheckedContinuation<Value?, Never>?>

    init(_ continuation: CheckedContinuation<Value?, Never>) {
        state = Mutex(continuation)
    }

    func resume(_ value: Value?) {
        let continuation = state.withLock { state -> CheckedContinuation<Value?, Never>? in
            let continuation = state
            state = nil
            return continuation
        }
        continuation?.resume(returning: value)
    }
}

/// Island AX reads (D14, review 2).
///
/// `perform` runs on `AXSerialThread`, never the cooperative pool. Each request returns unknown
/// 0.1 s after it starts, even if `perform` is still blocked. A later request for a pid whose
/// earlier call is still running returns unknown at once instead of queueing behind it.
public final class AXReader: Sendable {
    public static let threadName = AXSerialThread.name

    private let thread = AXSerialThread()
    private let busy = Mutex<Set<pid_t>>([])
    private let timers = DispatchQueue(label: "io.github.camkeith.halo.ax-deadline")

    public init() {}

    public func read<Value: Sendable & Equatable>(
        pid: pid_t,
        perform: @escaping @Sendable () -> Value?
    ) async -> AXReadResult<Value> {
        let claimed = busy.withLock { busy -> Bool in
            if busy.contains(pid) { return false }
            busy.insert(pid)
            return true
        }
        guard claimed else { return .unknown }

        let start = ContinuousClock.now
        let value: Value? = await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
            let gate = ResumeOnce(continuation)
            let timer = DispatchSource.makeTimerSource(queue: self.timers)
            timer.schedule(deadline: .now() + .milliseconds(100), leeway: .milliseconds(1))
            timer.setEventHandler { gate.resume(nil) }
            timer.resume()
            self.thread.enqueue { [self] in
                let produced = perform()
                _ = self.busy.withLock { $0.remove(pid) }
                timer.cancel()
                gate.resume(produced)
            }
        }
        if ContinuousClock.now >= start.advanced(by: AXReaderPolicy.deadline) { return .unknown }
        if let value { return .value(value) }
        return .unknown
    }
}

#if !HALO_APP_STORE
    /// 0.1 s messaging timeout on one element. Never applied to the system-wide element.
    public enum AXMessaging {
        public static let timeout: Float = 0.1

        public static func prepare(
            _ element: AXUIElement,
            apply: (_ element: AXUIElement, _ seconds: Float) -> Void = { element, seconds in
                AXUIElementSetMessagingTimeout(element, seconds)
            }
        ) {
            if CFEqual(element, AXUIElementCreateSystemWide()) { return }
            apply(element, timeout)
        }
    }
#endif

/// Prepares every element before it is read, including an element an earlier step returned.
/// A system-wide element is not prepared and stops the chain.
public enum AXPreparedChain {
    public static func read<Element: Equatable, Value>(
        root: Element,
        isSystemWide: (Element) -> Bool,
        steps: [String],
        prepare: (Element) -> Void,
        copy: (Element, String) -> Element?,
        value: (Element, String) -> Value?
    ) -> Value? {
        if isSystemWide(root) || steps.isEmpty { return nil }
        prepare(root)
        var current = root
        for (index, step) in steps.enumerated() {
            if index == steps.count - 1 { return value(current, step) }
            guard let next = copy(current, step) else { return nil }
            if isSystemWide(next) { return nil }
            prepare(next)
            current = next
        }
        return nil
    }
}
