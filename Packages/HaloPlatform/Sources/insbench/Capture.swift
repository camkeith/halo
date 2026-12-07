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
    let pid = option("--pid", in: arguments).flatMap { pid_t($0) } ?? getpid()
    if arguments.contains("--is-running-input") {
        emitLine("{\"isRunningInput\":\(CaptureRun.isRunningInput(pid: pid).json)}")
        exit(0)
    }
    if let index = arguments.firstIndex(of: "--verdict-real-app") {
        // Each file is `log show` output of one path's launches (add-capture-hub D12 item 3); only the numbers
        // of the `dictation audio` and `dictation done` lines are read.
        guard index + 2 < arguments.count,
            let hub = try? String(contentsOfFile: arguments[index + 1], encoding: .utf8),
            let legacy = try? String(contentsOfFile: arguments[index + 2], encoding: .utf8)
        else {
            printUsage()
            exit(2)
        }
        let verdict = PairedVerdict.realApp(hubLog: hub, legacyLog: legacy)
        emitLine(verdict.jsonLine())
        exit(verdict.passed ? 0 : 1)
    }
    guard let runsText = option("--runs", in: arguments), let runs = Int(runsText), runs > 0 else {
        printUsage()
        exit(2)
    }
    if arguments.contains("--paired") {
        let pairedRun = PairedCaptureRun(runs: runs, device: HubCaptureRun.Device(arguments))
        Task { @MainActor in
            await pairedRun.run()
            exit(0)
        }
        dispatchMain()
    }
    if arguments.contains("--hub") {
        let hubRun = HubCaptureRun(
            runs: runs, device: HubCaptureRun.Device(arguments), pause: arguments.contains("--pause"))
        Task { @MainActor in
            await hubRun.run()
            exit(0)
        }
        dispatchMain()
    }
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

/// `insbench capture --hub` (add-capture-hub task 5.9, spike K1): the same checks on a `.dictation` client of a
/// real `CaptureHub`. Per run: start to the first sample's host time (`firstSampleMs`), start to the moment the
/// drain had it (`deliveredMs`), and `finishRecording(through: now)` to the stream's end (`finishMs`). The input
/// must be off while prepared, while the only client is paused and after the last release, and the system
/// default input must not change. Prints codes and timings only: never a device name or UID.
@MainActor
final class HubCaptureRun {
    /// The device to pin: the default input, a UID, the built-in input, or the first input that is not the default.
    enum Device {
        case systemDefault
        case uid(String)
        case builtIn
        case nonDefault

        init(_ arguments: [String]) {
            if let uid = option("--uid", in: arguments) {
                self = .uid(uid)
            } else if arguments.contains("--builtin") {
                self = .builtIn
            } else if arguments.contains("--nondefault") {
                self = .nonDefault
            } else {
                self = .systemDefault
            }
        }

        /// The UID to select (nil follows the default input); nil when the device is not connected.
        func resolve() -> String?? {
            switch self {
            case .systemDefault:
                return .some(nil)
            case .uid(let uid):
                return InputDevice.objectID(uid: uid) == nil ? nil : .some(uid)
            case .builtIn:
                return InputDevice.all().first(where: \.isBuiltIn).map { .some($0.uid) }
            case .nonDefault:
                let current = InputDevice.current()?.uid
                return InputDevice.all().first(where: { $0.uid != current }).map { .some($0.uid) }
            }
        }
    }

    private let runs: Int
    private let device: Device
    private let pause: Bool
    private let hub = CaptureHub()
    private let client: CaptureClient
    private let pid = getpid()

    init(runs: Int, device: Device, pause: Bool) {
        self.runs = runs
        self.device = device
        self.pause = pause
        client = hub.client(role: .dictation)
    }

    func run() async {
        let defaultBefore = InputDevice.defaultInputID()
        guard let uid = device.resolve() else {
            emitLine("{\"device\":\"notConnected\"}")
            exit(1)
        }
        await prepare(uid)
        for index in 0..<runs {
            guard let timings = await record(run: index) else {
                emitDefault(unchangedFrom: defaultBefore)
                exit(1)
            }
            emitLine("{\"run\":\(index),\(timings.json)}")
            if pause && index == runs / 2 { await pauseAndResume() }
            try? await Task.sleep(for: .milliseconds(500))
        }
        await release(defaultBefore: defaultBefore)
    }

    /// Pins the client to `uid`, prepares it and prints whether the input runs while prepared; exits on failure.
    func prepare(_ uid: String?) async {
        client.select(deviceUID: uid)
        do {
            try client.prepare()
        } catch {
            emitLine("{\"prepared\":false}")
            exit(1)
        }
        try? await Task.sleep(for: .seconds(1))
        emitLine("{\"prepared\":true,\"isRunningInput\":\(CaptureRun.isRunningInput(pid: pid).json)}")
    }

    /// Prints whether the input runs once the last demand is gone, and whether the default input changed.
    func release(defaultBefore: AudioObjectID?) async {
        // The drain stops the input once the last demand is gone.
        try? await Task.sleep(for: .milliseconds(500))
        emitLine("{\"releasedRunningInput\":\(CaptureRun.isRunningInput(pid: pid).json)}")
        emitDefault(unchangedFrom: defaultBefore)
    }

    /// One dictation-shaped run: start, record 300 ms past the first sample, finish through now, stop.
    func record(run index: Int) async -> RunTimings? {
        await RunTimings.measure(run: index, capture: client)
    }

    /// Records for 300 ms, pauses for 1 s (reading `isRunningInput` 500 ms in, with no other client), resumes and
    /// records 500 ms more: joined when the same stream kept going and gained chunks.
    func pauseAndResume() async {
        do {
            try client.start()
        } catch {
            emitLine("{\"pausedRunningInput\":null,\"pauseJoined\":false}")
            return
        }
        let stream = client.beginRecording()
        let chunks = Counter()
        let consumer = Task {
            for await _ in stream { chunks.count += 1 }
            chunks.ended = true
        }
        try? await Task.sleep(for: .milliseconds(300))
        client.pauseInput()
        try? await Task.sleep(for: .milliseconds(500))
        let pausedRunning = CaptureRun.isRunningInput(pid: pid)
        try? await Task.sleep(for: .milliseconds(500))
        let beforeResume = chunks.count
        var resumed = true
        do {
            try client.start()
        } catch {
            resumed = false
        }
        try? await Task.sleep(for: .milliseconds(500))
        let joined = resumed && !chunks.ended && chunks.count > beforeResume
        client.stop()
        await consumer.value
        emitLine("{\"pausedRunningInput\":\(pausedRunning.json),\"pauseJoined\":\(joined.json)}")
    }

    private func emitDefault(unchangedFrom before: AudioObjectID?) {
        emitLine("{\"defaultInputUnchanged\":\((InputDevice.defaultInputID() == before).json)}")
    }

    @MainActor private final class Counter {
        var count = 0
        var ended = false
    }
}

/// One dictation-shaped run's timings: start to the first sample's host time, start to the moment it was seen, and
/// `finishRecording(through: now)` to the stream's end.
@MainActor
struct RunTimings {
    var firstSampleMs: Double
    var deliveredMs: Double
    var finishMs: Double

    var json: String {
        "\"firstSampleMs\":\(CaptureRun.format(firstSampleMs)),\"deliveredMs\":\(CaptureRun.format(deliveredMs)),"
            + "\"finishMs\":\(CaptureRun.format(finishMs))"
    }

    /// Start, record 300 ms past the first sample, finish through now, stop. Prints a failure line and returns nil
    /// when the capture does not start or no sample arrives within 3 s.
    static func measure(run index: Int, capture: any MicrophoneCapturing) async -> RunTimings? {
        let begin = mach_absolute_time()
        do {
            try capture.start()
        } catch {
            emitLine("{\"run\":\(index),\"started\":false}")
            return nil
        }
        let stream = capture.beginRecording()
        let consumer = Task { for await _ in stream {} }
        guard let seen = waitForFirstSample(capture), let hostTime = capture.firstBufferHostTime else {
            emitLine("{\"run\":\(index),\"firstSample\":false}")
            capture.stop()
            return nil
        }
        try? await Task.sleep(for: .milliseconds(300))
        let finishBegin = mach_absolute_time()
        await capture.finishRecording(through: finishBegin)
        let finishEnd = mach_absolute_time()
        await consumer.value
        capture.stop()
        return RunTimings(
            firstSampleMs: CaptureRun.milliseconds(Int64(hostTime) - Int64(begin)),
            deliveredMs: CaptureRun.milliseconds(Int64(seen) - Int64(begin)),
            finishMs: CaptureRun.milliseconds(Int64(finishEnd) - Int64(finishBegin)))
    }

    /// Polls for the capture's first sample; returns the mach time it was seen, nil after 3 s.
    private static func waitForFirstSample(_ capture: any MicrophoneCapturing) -> UInt64? {
        let deadline = mach_absolute_time() + CaptureRun.ticks(milliseconds: 3_000)
        while mach_absolute_time() < deadline {
            if capture.firstBufferHostTime != nil { return mach_absolute_time() }
            usleep(100)
        }
        return nil
    }
}

/// `insbench capture --paired` (add-capture-hub D12 item 2, task 9.5): the legacy `MicrophoneCapture` and a
/// `.dictation` hub client on the same device, alternating run by run with the first path swapped each pair. One
/// line per run, the hub's `isRunningInput` lines (prepared, paused alone, released), the default-input check, and
/// last a summary from `PairedVerdict` in device mode. Codes and timings only: never a device name or UID.
@MainActor
final class PairedCaptureRun {
    private let runs: Int
    private let device: HubCaptureRun.Device
    private let hubRun: HubCaptureRun
    private let legacy = MicrophoneCapture()

    init(runs: Int, device: HubCaptureRun.Device) {
        self.runs = runs
        self.device = device
        hubRun = HubCaptureRun(runs: runs, device: device, pause: false)
    }

    func run() async {
        let defaultBefore = InputDevice.defaultInputID()
        guard let uid = device.resolve() else {
            emitLine("{\"device\":\"notConnected\"}")
            exit(1)
        }
        legacy.select(deviceUID: uid)
        do {
            try legacy.prepare()
        } catch {
            emitLine("{\"prepared\":false}")
            exit(1)
        }
        await hubRun.prepare(uid)

        var samples: [PairedVerdict.Key: [Double]] = [:]
        for index in 0..<runs {
            let hubFirst = (index / 2).isMultiple(of: 2)
            let path: PairedVerdict.Path = index.isMultiple(of: 2) == hubFirst ? .hub : .old
            let timings: RunTimings?
            if path == .hub {
                timings = await hubRun.record(run: index)
            } else {
                timings = await RunTimings.measure(run: index, capture: legacy)
                try? legacy.prepare()
            }
            guard let timings else {
                await hubRun.release(defaultBefore: defaultBefore)
                exit(1)
            }
            emitLine("{\"path\":\"\(path == .hub ? "hub" : "legacy")\",\"run\":\(index),\(timings.json)}")
            samples[PairedVerdict.Key(path, .cold, .keyToAudioMs), default: []].append(timings.firstSampleMs)
            samples[PairedVerdict.Key(path, .cold, .keyToDeliveredMs), default: []].append(timings.deliveredMs)
            if path == .hub { samples[PairedVerdict.Key(.hub, .cold, .finishMs), default: []].append(timings.finishMs) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        legacy.stop()
        await hubRun.pauseAndResume()
        await hubRun.release(defaultBefore: defaultBefore)
        emitLine(PairedVerdict(samples, mode: .device).jsonLine())
    }
}

extension Bool? {
    /// JSON for an optional flag: `null` when it could not be read.
    fileprivate var json: String { map { $0 ? "true" : "false" } ?? "null" }
}

extension Bool {
    fileprivate var json: String { self ? "true" : "false" }
}
