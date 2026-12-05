// `insbench capture` (add-dictation design.md D6 spike S2, task 5.4). Runs the real
// `MicrophoneCapture`: after `prepare()` the process must not be running input (the
// microphone indicator stays off); `start()` to the first tap buffer must stay within the
// hotkey-to-audio budget; a pause must stop the input and continue the same recording.
// Output is codes and timings only: never audio, device names or UIDs.

import CoreAudio
import Foundation
import HaloPlatform

@MainActor
func runCapture(_ arguments: [String]) -> Never {
    guard let runsText = option("--runs", in: arguments), let runs = Int(runsText), runs > 0 else {
        printUsage()
        exit(2)
    }
    let pid = option("--pid", in: arguments).flatMap { pid_t($0) } ?? getpid()
    let run = CaptureRun(
        runs: runs, deviceUID: option("--uid", in: arguments), pause: arguments.contains("--pause"), pid: pid)
    Task { @MainActor in
        await run.run()
        exit(0)
    }
    dispatchMain()
}

@MainActor
final class CaptureRun {
    private let runs: Int
    private let deviceUID: String?
    private let pause: Bool
    private let pid: pid_t
    private let capture = MicrophoneCapture()
    private var chunks = 0
    private var streamEnded = false

    init(runs: Int, deviceUID: String?, pause: Bool, pid: pid_t) {
        self.runs = runs
        self.deviceUID = deviceUID
        self.pause = pause
        self.pid = pid
    }

    func run() async {
        if let deviceUID, InputDevice.objectID(uid: deviceUID) == nil {
            emitLine("{\"device\":\"notConnected\"}")
            exit(1)
        }
        capture.select(deviceUID: deviceUID)
        do {
            try capture.prepare()
        } catch {
            emitLine("{\"prepared\":false}")
            exit(1)
        }
        try? await Task.sleep(for: .seconds(1))
        emitLine("{\"prepared\":true,\"isRunningInput\":\(Self.isRunningInput(pid: pid).json)}")

        // `firstBufferMs` is start() to the first tap buffer's `AVAudioTime.hostTime` (the
        // capture time of its first sample), the clock D6's `keyToAudioMs` uses; the p50 and
        // p95 are over it. `deliveredMs` is when the tap block handed that buffer over: later
        // by the buffer's length, because `AVAudioNode` taps deliver at least 100 ms per buffer.
        var captured: [Double] = []
        var delivered: [Double] = []
        for index in 0..<runs {
            let begin = mach_absolute_time()
            do {
                try capture.start()
            } catch {
                emitLine("{\"run\":\(index),\"started\":false}")
                exit(1)
            }
            guard let seen = waitForFirstBuffer(), let hostTime = capture.firstBufferHostTime else {
                emitLine("{\"run\":\(index),\"firstBuffer\":false}")
                exit(1)
            }
            captured.append(Self.milliseconds(Int64(hostTime) - Int64(begin)))
            delivered.append(Self.milliseconds(Int64(seen) - Int64(begin)))
            emitLine(
                "{\"run\":\(index),\"firstBufferMs\":\(Self.format(captured[index])),"
                    + "\"deliveredMs\":\(Self.format(delivered[index]))}")
            if pause && index == runs / 2 { await pauseAndResume() }
            capture.stop()
            do {
                try capture.prepare()
            } catch {
                emitLine("{\"run\":\(index),\"prepared\":false}")
                exit(1)
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        capture.stop()
        emitLine(
            "{\"deliveredP50\":\(Self.format(Self.percentile(0.5, of: delivered))),"
                + "\"deliveredP95\":\(Self.format(Self.percentile(0.95, of: delivered)))}")
        emitLine(
            "p50=\(Self.format(Self.percentile(0.5, of: captured))) "
                + "p95=\(Self.format(Self.percentile(0.95, of: captured)))")
    }

    static func percentile(_ p: Double, of values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((p * Double(sorted.count)).rounded(.up)) - 1)]
    }

    /// Records for 300 ms, pauses for 1 s (reading `isRunningInput` 500 ms in), resumes and
    /// records 500 ms more: joined when the same stream kept going and gained chunks.
    private func pauseAndResume() async {
        let stream = capture.beginRecording()
        chunks = 0
        streamEnded = false
        let consumer = Task { @MainActor in
            for await _ in stream { chunks += 1 }
            streamEnded = true
        }
        try? await Task.sleep(for: .milliseconds(300))
        capture.pauseInput()
        try? await Task.sleep(for: .milliseconds(500))
        let pausedRunning = Self.isRunningInput(pid: pid)
        try? await Task.sleep(for: .milliseconds(500))
        let beforeResume = chunks
        var resumed = true
        do {
            try capture.start()
        } catch {
            resumed = false
        }
        try? await Task.sleep(for: .milliseconds(500))
        let joined = resumed && !streamEnded && chunks > beforeResume
        capture.endRecording()
        await consumer.value
        emitLine("{\"pausedRunningInput\":\(pausedRunning.json),\"pauseJoined\":\(joined.json)}")
    }

    /// Polls for the first tap buffer; returns the mach time it was seen, nil after 3 s.
    private func waitForFirstBuffer() -> UInt64? {
        let deadline = mach_absolute_time() + Self.ticks(milliseconds: 3_000)
        while mach_absolute_time() < deadline {
            if capture.firstBufferHostTime != nil { return mach_absolute_time() }
            usleep(100)
        }
        return nil
    }

    /// `kAudioProcessPropertyIsRunningInput` of the process's CoreAudio object; nil when it cannot be read.
    static func isRunningInput(pid: pid_t) -> Bool? {
        var pid = pid
        var processObject = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size,
                &processObject) == noErr, processObject != kAudioObjectUnknown
        else { return nil }
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioProcessPropertyIsRunningInput
        guard AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, &running) == noErr else { return nil }
        return running != 0
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func milliseconds(_ ticks: Int64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e6
    }

    static func ticks(milliseconds: UInt64) -> UInt64 {
        milliseconds * 1_000_000 * UInt64(timebase.denom) / UInt64(timebase.numer)
    }

    static func format(_ ms: Double) -> String { String(format: "%.2f", ms) }
}

extension Bool? {
    /// JSON for an optional flag: `null` when it could not be read.
    fileprivate var json: String { map { $0 ? "true" : "false" } ?? "null" }
}

extension Bool {
    fileprivate var json: String { self ? "true" : "false" }
}
