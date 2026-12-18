import Darwin
import Foundation

/// Content-free observations used by the opt-in Vault G0 fixture.
public enum VaultWorkEvent: Sendable {
    case step(
        start: ContinuousClock.Instant, end: ContinuousClock.Instant, cpuMs: Double,
        file: String = #fileID, line: Int = #line)
    case count(VaultWorkCounter, Int, at: ContinuousClock.Instant)
    case exchange(at: ContinuousClock.Instant)
}

public enum VaultWorkCounter: String, Sendable {
    case scanned, parsed, indexed, committed
    case markdownBytes, packBytes, records, jsonlBytes, maxSizeAssets
    case published, verified, retired, acIdleChecks
}

public enum VaultWorkTrace {
    #if DEBUG
        @TaskLocal public static var observer: (@Sendable (VaultWorkEvent) -> Void)?
    #endif

    // Export crosses app and store boundaries. Scope the gate to the export task so shared
    // scan and attachment helpers retain their ordinary behavior for other callers.
    @TaskLocal public static var exportAdmission: (@Sendable () -> ContinuousClock.Instant?)?

    public static func exportUnit<Value>(
        waitForWork: @Sendable () async throws -> Void, file: String = #fileID, line: Int = #line,
        _ body: () throws -> Value
    ) async throws -> Value {
        guard let admit = exportAdmission else { return try measure(file: file, line: line, body) }
        while true {
            try Task.checkCancellation()
            if let start = admit() {
                return try measure(startingAt: start, file: file, line: line, body)
            }
            try await waitForWork()
        }
    }

    /// The CPU clock is sampled on both sides of a synchronous unit, on the same thread.
    @inline(__always)
    public static func measure<Value>(
        startingAt admission: ContinuousClock.Instant? = nil, file: String = #fileID, line: Int = #line,
        _ body: () throws -> Value
    ) rethrows -> Value {
        #if DEBUG
            if let observer, let cpuBefore = threadMilliseconds() {
                let start = admission ?? ContinuousClock.now
                defer {
                    if let cpuAfter = threadMilliseconds(), cpuAfter > cpuBefore {
                        observer(.step(start: start, end: .now, cpuMs: cpuAfter - cpuBefore, file: file, line: line))
                    }
                }
                return try body()
            }
        #endif
        return try body()
    }

    @inline(__always)
    public static func count(_ counter: VaultWorkCounter, by amount: Int = 1) {
        #if DEBUG
            if amount > 0 { observer?(.count(counter, amount, at: .now)) }
        #endif
    }

    @inline(__always)
    public static func exchange() {
        #if DEBUG
            observer?(.exchange(at: .now))
        #endif
    }

    #if DEBUG
        private static func threadMilliseconds() -> Double? {
            var time = timespec()
            guard clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time) == 0 else { return nil }
            return Double(time.tv_sec) * 1_000 + Double(time.tv_nsec) / 1_000_000
        }
    #endif
}
