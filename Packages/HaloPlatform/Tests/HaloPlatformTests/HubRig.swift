import Darwin
import Foundation
import Synchronization

@testable import HaloPlatform

extension CaptureTiming {
    /// Waits for hub tests: finishes complete by cycles (the deadline is far), no stall unless a test asks.
    static let test = CaptureTiming(
        finishDeadline: .seconds(2), stallTimeout: .seconds(60), firstCycleTimeout: .seconds(60),
        stallRepeatWindow: .seconds(2), startRetryDelay: .milliseconds(5))
}

/// A hub over a stepped `SyntheticInput` with fixed devices: "A" is 1, "B" is 2, the default input is 9.
@MainActor
final class HubRig {
    static let devices = CaptureDevices(resolve: { ["A": 1, "B": 2][$0] }, defaultInput: { 9 })
    static let rate = 48_000.0
    /// Host ticks of one 512-frame cycle at 48 kHz.
    static let period = SyntheticInput.ticks(seconds: 512 / rate)

    let input: SyntheticInput
    let hub: CaptureHub
    /// Clients a helper made that must live as long as the rig.
    private var kept: [CaptureClient] = []

    init(
        sampleRate: Double = HubRig.rate, timing: CaptureTiming = .test,
        signal: @escaping @Sendable (Int) -> Float = { _ in 0 }
    ) {
        input = SyntheticInput(sampleRate: sampleRate, signal: signal)
        hub = CaptureHub(input: input, timing: timing, devices: Self.devices)
    }

    /// Delivers `cycles` cycles in groups the staging ring holds, letting the drain finish each group.
    /// `hostTimes` maps the cycle's index in this call to its first frame's host time.
    func step(_ cycles: Int, samples: Int = 512, hostTimes: ((Int) -> UInt64)? = nil) async {
        var done = 0
        while done < cycles {
            let count = min(20, cycles - done)
            let offset = done
            input.deliver(cycles: count, samples: samples, hostTimes: hostTimes.map { times in { times(offset + $0) } })
            done += count
            await hub.settle()
        }
        await hub.settle()
    }

    func keep(_ client: CaptureClient) { kept.append(client) }

    /// Host times that continue at the input's rate from `base`.
    static func times(from base: UInt64, period: UInt64 = HubRig.period) -> (Int) -> UInt64 {
        { base + UInt64($0) * period }
    }
}

/// A value behind a lock that escaping closures can share.
final class Locked<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>

    init(_ value: Value) { mutex = Mutex(value) }

    var value: Value { mutex.withLock { $0 } }

    func set(_ value: Value) { mutex.withLock { $0 = value } }

    func append<Element>(_ element: Element) where Value == [Element] {
        mutex.withLock { $0.append(element) }
    }
}

/// Every event a client receives, collected in the background.
@MainActor
final class EventLog {
    private let events = Locked<[MicrophoneCaptureEvent]>([])
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<MicrophoneCaptureEvent>) {
        task = Task { [events] in
            for await event in stream { events.append(event) }
        }
    }

    isolated deinit { task?.cancel() }

    var all: [MicrophoneCaptureEvent] { events.value }

    /// The events after a short wait, for checks that something did not arrive.
    func settled() async -> [MicrophoneCaptureEvent] {
        try? await Task.sleep(for: .milliseconds(30))
        return all
    }
}

/// A recording's samples, collected until its stream ends.
final class Recording: Sendable {
    private let collected = Locked<[Float]>([])
    private let finished = Locked(false)
    private let endInstant = Locked<ContinuousClock.Instant?>(nil)
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<[Float]>) {
        task = Task { [collected, finished, endInstant] in
            for await chunk in stream { collected.set(collected.value + chunk) }
            endInstant.set(ContinuousClock.now)
            finished.set(true)
        }
    }

    /// When the stream ended, read off the main actor. A parallel run keeps the main actor busy for up to
    /// seconds under load, so a time read after the hop back to it measures that queue, not the capture.
    var endedAt: ContinuousClock.Instant? { endInstant.value }

    var samples: [Float] { collected.value }
    var ended: Bool { finished.value }

    /// Every sample, once the stream has ended.
    func all() async -> [Float] {
        await task.value
        return collected.value
    }
}

/// A timed recording's chunks, collected until its stream ends.
final class TimedRecording: Sendable {
    private let collected = Locked<[TimedChunk]>([])
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<TimedChunk>) {
        task = Task { [collected] in
            for await chunk in stream { collected.append(chunk) }
        }
    }

    var chunks: [TimedChunk] { collected.value }

    /// Every chunk, once the stream has ended.
    func all() async -> [TimedChunk] {
        await task.value
        return collected.value
    }
}

/// Root mean square in dBFS of `samples`.
func dbfs(_ samples: ArraySlice<Float>) -> Double {
    MicrophoneCapture.dBFS(rms: MicrophoneCapture.rms(samples))
}

/// Milliseconds between two host times (signed).
func milliseconds(from start: UInt64, to end: UInt64) -> Double {
    let timebase = MachTimebase.live
    let nanoseconds = Double(Int64(bitPattern: end &- start)) * Double(timebase.numer) / Double(timebase.denom)
    return nanoseconds / 1e6
}
