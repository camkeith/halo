#if DEBUG
    import Foundation
    import Synchronization

    /// A background condition for `make g0` (add-dictation-cleanup design.md D13). `steps()` returns the durations in
    /// milliseconds of the background work's steps since the last `start()`, empty for a load with no steps. Row 13's
    /// GPU loads take this shape.
    protocol G0Load: AnyObject {
        var name: String { get }
        func start() async
        func stop() async
        func steps() -> [Double]
    }

    /// No background work.
    final class IdleLoad: G0Load {
        let name: String

        init(name: String = "idle") {
            self.name = name
        }

        func start() async {}
        func stop() async {}
        func steps() -> [Double] { [] }
    }

    /// Half the cores at `.utility` QoS doing integer work in steps of about 20 ms (calibrated at start), each step's
    /// wall time recorded. A step that takes much longer than 20 ms means dictation work held the core.
    final class SpinLoad: G0Load {
        let name = "spin"
        let threadCount: Int
        private let shared = SpinShared()

        init(threadCount: Int = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)) {
            self.threadCount = threadCount
        }

        /// Threads still running their loop.
        var runningThreads: Int { shared.state.withLock { $0.alive } }

        func start() async {
            let iterations = shared.iterationsPerStep()
            shared.state.withLock { state in
                state.running = true
                state.steps = []
                state.alive += threadCount
            }
            for _ in 0..<threadCount {
                let thread = Thread { [shared] in shared.spin(iterations: iterations) }
                thread.qualityOfService = .utility
                thread.name = "g0-spin"
                thread.start()
            }
        }

        func stop() async {
            shared.state.withLock { $0.running = false }
            while runningThreads > 0 { try? await Task.sleep(for: .milliseconds(2)) }
        }

        func steps() -> [Double] { shared.state.withLock { $0.steps } }
    }

    nonisolated final class SpinShared: Sendable {
        struct State {
            var running = false
            var alive = 0
            var steps: [Double] = []
            /// Keeps the integer work observable, so the optimizer cannot drop it.
            var sink: UInt64 = 0
        }

        static let stepMilliseconds = 20.0
        let state = Mutex(State())

        /// The iteration count that takes about one 20 ms step on this core.
        func iterationsPerStep() -> Int {
            let probe = 1_000_000
            let start = ContinuousClock.now
            let value = Self.work(probe, seed: 1)
            let elapsed = Self.milliseconds(start.duration(to: .now))
            state.withLock { $0.sink ^= value }
            return max(1, Int(Double(probe) * Self.stepMilliseconds / max(elapsed, 0.001)))
        }

        func spin(iterations: Int) {
            var seed: UInt64 = 1
            while state.withLock({ $0.running }) {
                let start = ContinuousClock.now
                seed = Self.work(iterations, seed: seed)
                let step = Self.milliseconds(start.duration(to: .now))
                state.withLock { state in
                    state.steps.append(step)
                    state.sink ^= seed
                }
            }
            state.withLock { $0.alive -= 1 }
        }

        static func work(_ iterations: Int, seed: UInt64) -> UInt64 {
            var value = seed
            for index in 0..<iterations { value = value &* 6_364_136_223_846_793_005 &+ UInt64(index) }
            return value
        }

        static func milliseconds(_ duration: Duration) -> Double {
            let parts = duration.components
            return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
        }
    }
#endif
