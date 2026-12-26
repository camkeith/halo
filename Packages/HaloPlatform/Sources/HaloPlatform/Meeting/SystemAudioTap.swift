import AVFoundation
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import HaloCore
import Synchronization

/// Why the system audio tap could not be built.
public enum SystemAudioTapError: Error, Equatable, Sendable {
    /// Core Audio has no process object required by the selected scope.
    case noProcessObject
    /// There is no default output device to host the tap.
    case noOutputDevice
    /// The tap's format is not Float32 linear PCM.
    case unsupportedFormat
    /// A Core Audio call failed with this status.
    case status(OSStatus)
}

/// The live Others track: a stereo process tap inside a private, non-stacked aggregate device whose main
/// sub-device is the current default output, with drift compensation.
///
/// The IO block only mixes the cycle to mono into a preallocated `StagingRing` with the IO's host time and signals
/// the drain (the hub's realtime rules, add-capture-hub D3 and D14): no lock, allocation, logging or await. The
/// `halo.system-audio` drain thread converts to 16 kHz, emits `TimedChunk`s of 100 ms, rebuilds the tap on a
/// default output change, a tap format change, a `coreaudiod` restart or a scoped process membership change,
/// and runs `TapWatchdog`. This is the only
/// file that may create a process tap or an aggregate device (lint guard `tapConfinement`).
public final class SystemAudioTap: SystemAudioSource {
    public enum Scope: Sendable, Equatable {
        case callApp(bundleID: String)
        case allApps

        func includes(_ process: AudioProcess) -> Bool {
            switch self {
            case .callApp(let bundleID):
                guard let actual = process.bundleID, !CallDetector.sharedWebKitProcess(actual) else { return false }
                return actual == bundleID || CallDetector.knownApp(for: actual)?.id == bundleID
            case .allApps:
                return true
            }
        }

        /// Nil is the global scope. An empty set is a call app with no eligible audio processes right now.
        func membership(in processes: @autoclosure () -> [AudioProcess]) -> Set<ProcessMember>? {
            guard case .callApp = self else { return nil }
            return Set(processes().filter(includes).map(ProcessMember.init))
        }

        func changedMembership(
            since previous: Set<ProcessMember>?, in processes: @autoclosure () -> [AudioProcess]
        ) -> Set<ProcessMember>? {
            guard let current = membership(in: processes()), current != (previous ?? []) else { return nil }
            return current
        }
    }

    /// Include the PID as well as the object ID so a reused Core Audio ID still causes a rebuild.
    struct ProcessMember: Hashable, Sendable {
        let objectID: AudioObjectID
        let pid: pid_t

        init(_ process: AudioProcess) {
            objectID = process.objectID
            pid = process.pid
        }
    }

    private static let chunkSize = 1_600

    /// A gap between IO cycles longer than this starts a new run with a discontinuity.
    static let gapSeconds = 0.020
    /// A host-time deviation longer than this re-anchors the run silently (clock drift).
    private static let driftSeconds = 0.001

    private enum Change: Int {
        case output = 1
        case format = 2
        case service = 4
        case processes = 8
    }

    private final class Recording: Sendable {
        let sender = SystemAudioRecording.Sender()
        let changes = Atomic(0)
    }

    /// Everything one build made; torn down as a whole.
    private struct Parts {
        var tapID: AudioObjectID
        var aggregateID: AudioObjectID
        var ioProcID: AudioDeviceIOProcID?
        var ring: StagingRing
        var converter: AVAudioConverter
        var sampleRate: Double
        var formatListener: AudioObjectPropertyListenerBlock
        var membership: Set<ProcessMember>?
    }

    /// A stretch of contiguous IO cycles: host time of its first frame, frames read and 16 kHz samples made since.
    private struct Run {
        var hostTime: UInt64
        var inputFrames = 0
        var output = 0
    }

    private struct State {
        var recording: Recording?
        var parts: Parts?
        var running = false
        var watchdog = TapWatchdog(now: 0)
        var run: Run?
        var pending: [Float] = []
        var pendingHostTime: UInt64 = 0
        var discontinuityNext = false
        var batch = StagedBatch()
        var overrunsSeen = 0
        var systemListeners: [(AudioObjectPropertySelector, AudioObjectPropertyListenerBlock)] = []
    }

    private let scope: Scope
    private let processList: any AudioProcessList
    private let timebase = MachTimebase.live
    private let signal = CaptureDrainSignal()
    private let ioQueue = DispatchQueue(label: "halo.system-audio.io", qos: .userInteractive)
    private let listenerQueue = DispatchQueue(label: "halo.system-audio.listeners")
    private let state = Mutex(State())

    public init(scope: Scope, processList: any AudioProcessList = CoreAudioProcessList()) {
        self.scope = scope
        self.processList = processList
        Self.startDrain(tap: self, signal: signal)
    }

    deinit {
        state.withLock { state in
            removeSystemListeners(&state)
            if let parts = state.parts { tearDown(parts) }
            state.parts = nil
            state.recording?.sender.finish()
        }
        signal.released.store(true, ordering: .sequentiallyConsistent)
        signal.signal()
    }

    /// The opt-in system-wide tap still excludes Halo's own output.
    public static func tapDescription(excluding process: AudioObjectID) -> CATapDescription {
        prepareDescription(CATapDescription(stereoGlobalTapButExcludeProcesses: [process]))
    }

    /// Capture only current process objects belonging to the call app, including its named helpers.
    static func tapDescription(including membership: Set<ProcessMember>) -> CATapDescription? {
        guard !membership.isEmpty else { return nil }
        return prepareDescription(CATapDescription(stereoMixdownOfProcesses: membership.map(\.objectID).sorted()))
    }

    private static func prepareDescription(_ description: CATapDescription) -> CATapDescription {
        description.name = "Halo Meeting Audio"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        return description
    }

    // MARK: SystemAudioSource

    public func start() throws -> SystemAudioRecording {
        let recording = try state.withLock { state -> Recording in
            if let recording = state.recording { return recording }
            let recording = Recording()
            // Subscribe before taking the first snapshot so a replacement during startup is reconciled too.
            if case .callApp = scope {
                try addSystemListener(
                    &state, recording: recording, selector: kAudioHardwarePropertyProcessObjectList,
                    change: .processes)
            }
            do {
                state.parts = try build(recording, membership: scope.membership(in: processList.processes()))
            } catch {
                removeSystemListeners(&state)
                throw error
            }
            state.recording = recording
            addSystemListeners(&state, recording: recording)
            state.running = true
            state.watchdog = TapWatchdog(now: now())
            state.discontinuityNext = true
            state.run = nil
            return recording
        }
        signal.signal()
        return recording.sender.recording
    }

    public func stop() {
        state.withLock { state in
            guard let recording = state.recording else { return }
            var chunks: [TimedChunk] = []
            halt(&state, chunks: &chunks)
            removeSystemListeners(&state)
            for chunk in chunks { recording.sender.chunks.yield(chunk) }
            recording.sender.finish()
            state.recording = nil
        }
        signal.signal()
    }

    // MARK: Build and tear down

    /// A tap, its aggregate device on the default output and a running IO proc.
    private func build(_ recording: Recording, membership: Set<ProcessMember>?) throws -> Parts {
        guard let outputUID = Self.defaultOutputUID() else { throw SystemAudioTapError.noOutputDevice }
        let description: CATapDescription
        switch scope {
        case .callApp:
            guard let membership, let scoped = Self.tapDescription(including: membership) else {
                throw SystemAudioTapError.noProcessObject
            }
            description = scoped
        case .allApps:
            guard let own = CoreAudioProcessList.ownProcessObject() else { throw SystemAudioTapError.noProcessObject }
            description = Self.tapDescription(excluding: own)
        }
        var tapID = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(description, &tapID))
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Halo Meeting Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]
            ],
        ]
        let created = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregateID)
        guard created == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            throw SystemAudioTapError.status(created)
        }
        var format = AudioStreamBasicDescription()
        let status = Self.read(kAudioTapPropertyFormat, of: tapID, into: &format)
        guard status == noErr, format.mFormatID == kAudioFormatLinearPCM,
            format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32, format.mSampleRate > 0,
            format.mChannelsPerFrame > 0,
            let mono = AVAudioFormat(standardFormatWithSampleRate: format.mSampleRate, channels: 1),
            let converter = MicrophoneCapture.makeConverter(from: mono)
        else {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            throw status == noErr ? SystemAudioTapError.unsupportedFormat : SystemAudioTapError.status(status)
        }
        var parts = Parts(
            tapID: tapID, aggregateID: aggregateID, ioProcID: nil, ring: StagingRing(sampleRate: format.mSampleRate),
            converter: converter, sampleRate: format.mSampleRate,
            formatListener: listener(for: .format, recording: recording), membership: membership)
        do {
            var address = Self.address(kAudioTapPropertyFormat)
            try Self.check(AudioObjectAddPropertyListenerBlock(tapID, &address, listenerQueue, parts.formatListener))
            var procID: AudioDeviceIOProcID?
            try Self.check(
                AudioDeviceCreateIOProcIDWithBlock(
                    &procID, aggregateID, ioQueue,
                    Self.ioBlock(
                        ring: parts.ring, tapChannels: Int(format.mChannelsPerFrame),
                        semaphore: signal.semaphore)))
            parts.ioProcID = procID
            // The first start of an aggregate device with a tap is what asks for System Audio Recording.
            try Self.check(AudioDeviceStart(aggregateID, procID))
        } catch {
            tearDown(parts)
            throw error
        }
        return parts
    }

    /// Stops the IO proc and destroys everything a build made. Once `AudioDeviceDestroyIOProcID` returns, the IO
    /// block is not called again, so the ring is reset only then.
    private func tearDown(_ parts: Parts, stopIO: Bool = true) {
        var address = Self.address(kAudioTapPropertyFormat)
        AudioObjectRemovePropertyListenerBlock(parts.tapID, &address, listenerQueue, parts.formatListener)
        if let procID = parts.ioProcID {
            if stopIO { AudioDeviceStop(parts.aggregateID, procID) }
            AudioDeviceDestroyIOProcID(parts.aggregateID, procID)
        }
        AudioHardwareDestroyAggregateDevice(parts.aggregateID)
        AudioHardwareDestroyProcessTap(parts.tapID)
        parts.ring.reset()
    }

    /// The realtime IO block (D3), formed in a nonisolated static function so no actor check runs on the IO
    /// thread: it mixes the tap's buffers of the cycle into `ring` and signals the drain. No lock, allocation,
    /// logging or await.
    private nonisolated static func ioBlock(
        ring: StagingRing, tapChannels: Int, semaphore: semaphore_t
    ) -> AudioDeviceIOBlock {
        { _, input, inputTime, _, _ in
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let tap = tapBuffers(in: list, channels: tapChannels)
            guard let index = tap.first, list[index].mNumberChannels > 0 else { return }
            let first = list[index]
            let frames = Int(first.mDataByteSize) / (Int(first.mNumberChannels) * MemoryLayout<Float>.size)
            guard frames > 0 else { return }
            let stamp = inputTime.pointee
            let hostTime = stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : mach_absolute_time()
            ring.write(channels: input, frameCount: frames, hostTime: hostTime, buffers: tap)
            semaphore_signal(semaphore)
        }
    }

    /// The tap's buffers in an aggregate device's input: the sub device's own input streams (a headset or built-in
    /// microphone) come first and the tap's stream last, so the call audio is the trailing buffers that hold the
    /// tap's `channels`. Never the microphone, which is the Me track's.
    nonisolated static func tapBuffers(in list: UnsafeMutableAudioBufferListPointer, channels: Int) -> Range<Int> {
        var lower = list.count
        var held = 0
        while lower > 0, held < max(channels, 1) {
            lower -= 1
            held += Int(list[lower].mNumberChannels)
        }
        return lower..<list.count
    }

    // MARK: Listeners

    private func listener(for change: Change, recording: Recording) -> AudioObjectPropertyListenerBlock {
        { [signal] _, _ in
            recording.changes.bitwiseOr(change.rawValue, ordering: .sequentiallyConsistent)
            signal.signal()
        }
    }

    private func addSystemListener(
        _ state: inout State, recording: Recording, selector: AudioObjectPropertySelector, change: Change
    ) throws {
        let block = listener(for: change, recording: recording)
        var address = Self.address(selector)
        let system = AudioObjectID(kAudioObjectSystemObject)
        try Self.check(AudioObjectAddPropertyListenerBlock(system, &address, listenerQueue, block))
        state.systemListeners.append((selector, block))
    }

    private func addSystemListeners(_ state: inout State, recording: Recording) {
        try? addSystemListener(
            &state, recording: recording, selector: kAudioHardwarePropertyDefaultOutputDevice, change: .output)
        try? addSystemListener(
            &state, recording: recording, selector: kAudioHardwarePropertyServiceRestarted, change: .service)
    }

    private func removeSystemListeners(_ state: inout State) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        for (selector, block) in state.systemListeners {
            var address = Self.address(selector)
            AudioObjectRemovePropertyListenerBlock(system, &address, listenerQueue, block)
        }
        state.systemListeners = []
    }

    // MARK: Drain

    private static func startDrain(tap: SystemAudioTap, signal: CaptureDrainSignal) {
        let thread = Thread { [weak tap] in
            defer { signal.exited.store(true, ordering: .sequentiallyConsistent) }
            while true {
                let running: Bool
                if let strong = tap { running = strong.isRunning } else { return }
                if running {
                    // Wakes at least once a second for the watchdog.
                    _ = semaphore_timedwait(signal.semaphore, mach_timespec_t(tv_sec: 1, tv_nsec: 0))
                } else {
                    _ = semaphore_wait(signal.semaphore)
                }
                if signal.released.load(ordering: .sequentiallyConsistent) { return }
                tap?.drainPass()
            }
        }
        thread.name = "halo.system-audio"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private var isRunning: Bool { state.withLock { $0.running } }

    private func drainPass() {
        state.withLock { state in
            guard state.running, let recording = state.recording else { return }
            let changed = recording.changes.exchange(0, ordering: .sequentiallyConsistent)
            var events: [SystemAudioEvent] = []
            var chunks: [TimedChunk] = []
            defer {
                // Serialize publication with stop, so the stop tail cannot overtake an earlier drained batch.
                for chunk in chunks { recording.sender.chunks.yield(chunk) }
                for event in events { recording.sender.events.yield(event) }
                if !state.running {
                    recording.sender.finish()
                    state.recording = nil
                }
            }
            if changed & Change.service.rawValue != 0 {
                rebuild(&state, recording: recording, reason: .service, events: &events, chunks: &chunks)
            } else if changed & Change.output.rawValue != 0 {
                rebuild(&state, recording: recording, reason: .output, events: &events, chunks: &chunks)
            } else if changed & Change.format.rawValue != 0 {
                rebuild(&state, recording: recording, reason: .format, events: &events, chunks: &chunks)
            } else if changed & Change.processes.rawValue != 0,
                let membership = scope.changedMembership(since: state.parts?.membership, in: processList.processes())
            {
                rebuild(
                    &state, recording: recording, reason: .processes, events: &events, chunks: &chunks,
                    membership: membership)
            }
            guard state.running, state.parts != nil else { return }
            if drain(&state, chunks: &chunks) > 0 { state.watchdog.cycle(at: now()) }
            switch state.watchdog.check(
                at: now(), othersPlaying: processList.processes().contains { $0.runsOutput && scope.includes($0) })
            {
            case .ok:
                break
            case .rebuild:
                HaloLog.app.notice("meeting tap stall")
                rebuild(&state, recording: recording, reason: .stalled, events: &events, chunks: &chunks)
            case .unavailable:
                HaloLog.app.notice("meeting tap stall")
                events.append(.unavailable)
                halt(&state, chunks: &chunks)
                removeSystemListeners(&state)
            }
        }
    }

    /// Reads every staged cycle, converts it to 16 kHz and collects 100 ms chunks. Returns the cycles read.
    private func drain(_ state: inout State, chunks: inout [TimedChunk]) -> Int {
        guard let parts = state.parts else { return 0 }
        var batch = StagedBatch()
        swap(&batch, &state.batch)
        defer { swap(&batch, &state.batch) }
        parts.ring.read(into: &batch)
        if parts.ring.overruns > state.overrunsSeen {
            state.overrunsSeen = parts.ring.overruns
            state.run = nil
        }
        var offset = 0
        for cycle in batch.cycles {
            let slice = Array(batch.samples[offset..<(offset + cycle.frameCount)])
            offset += cycle.frameCount
            place(cycle, rate: parts.sampleRate, in: &state, chunks: &chunks)
            let converted =
                MicrophoneCapture.makeBuffer(channels: [slice], sampleRate: parts.sampleRate).map {
                    MicrophoneCapture.convert($0, using: parts.converter)
                } ?? []
            append(converted, in: &state, chunks: &chunks)
        }
        return batch.cycles.count
    }

    /// Keeps the run when the cycle follows it; otherwise ends the pending chunk and starts a new run at the cycle,
    /// marking a discontinuity when the cycles are more than 20 ms apart (a gap, not drift).
    private func place(_ cycle: StagedCycle, rate: Double, in state: inout State, chunks: inout [TimedChunk]) {
        if let run = state.run {
            let expected = run.hostTime + ticks(seconds: Double(run.inputFrames) / rate)
            let deviation = abs(seconds(from: expected, to: cycle.hostTime))
            if deviation <= Self.driftSeconds {
                state.run?.inputFrames += cycle.frameCount
                return
            }
            if deviation > Self.gapSeconds { state.discontinuityNext = true }
        }
        flush(&state, chunks: &chunks)
        state.run = Run(hostTime: cycle.hostTime, inputFrames: cycle.frameCount)
    }

    private func append(_ samples: [Float], in state: inout State, chunks: inout [TimedChunk]) {
        guard let run = state.run, !samples.isEmpty else { return }
        if state.pending.isEmpty {
            state.pendingHostTime = run.hostTime + ticks(seconds: Double(run.output) / 16_000)
        }
        state.pending += samples
        state.run?.output += samples.count
        if state.pending.count >= Self.chunkSize { flush(&state, chunks: &chunks) }
    }

    /// Emits the pending samples as one chunk.
    private func flush(_ state: inout State, chunks: inout [TimedChunk]) {
        guard !state.pending.isEmpty else { return }
        chunks.append(
            TimedChunk(samples: state.pending, hostTime: state.pendingHostTime, discontinuity: state.discontinuityNext))
        state.discontinuityNext = false
        state.pending.removeAll(keepingCapacity: true)
    }

    /// Rebuilds on the current output. When a call app loses every eligible process, keep its streams and listener
    /// open with no tap. Returning processes rebuild within the same scope. Other failures stop only the Others track.
    private func rebuild(
        _ state: inout State, recording: Recording, reason: SystemAudioRebuildReason, events: inout [SystemAudioEvent],
        chunks: inout [TimedChunk], membership: Set<ProcessMember>? = nil
    ) {
        let selected = membership ?? scope.membership(in: processList.processes())
        HaloLog.app.notice("meeting tap rebuild reason=\(reason.rawValue, privacy: .public)")
        _ = drain(&state, chunks: &chunks)
        flush(&state, chunks: &chunks)
        if let parts = state.parts { tearDown(parts) }
        state.parts = nil
        state.run = nil
        state.overrunsSeen = 0
        state.discontinuityNext = true
        if selected?.isEmpty == true { return }
        do {
            state.parts = try build(recording, membership: selected)
            state.watchdog.cycle(at: now())
            events.append(.rebuilt(reason))
        } catch {
            // The process list can change between selection and AudioDeviceStart. Reconcile the new membership
            // instead of stopping a scoped recording because a selected process just exited.
            if selected != nil, scope.changedMembership(since: selected, in: processList.processes()) != nil {
                recording.changes.bitwiseOr(Change.processes.rawValue, ordering: .sequentiallyConsistent)
                signal.signal()
                return
            }
            HaloLog.app.notice("meeting tap failed code=\(Self.code(error), privacy: .public)")
            events.append(.unavailable)
            state.running = false
            removeSystemListeners(&state)
        }
    }

    /// Stops the IO, emits what is staged and tears the tap down.
    private func halt(_ state: inout State, chunks: inout [TimedChunk]) {
        if let parts = state.parts, let procID = parts.ioProcID {
            AudioDeviceStop(parts.aggregateID, procID)
        }
        _ = drain(&state, chunks: &chunks)
        flush(&state, chunks: &chunks)
        if let parts = state.parts { tearDown(parts, stopIO: false) }
        state.parts = nil
        state.run = nil
        state.overrunsSeen = 0
        state.running = false
        state.batch.zero()
    }

    // MARK: Core Audio helpers

    /// The default output device's UID, which the aggregate device is built on.
    fileprivate static func defaultOutputUID() -> String? {
        var device = AudioObjectID(kAudioObjectUnknown)
        guard
            read(kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject), into: &device)
                == noErr, device != kAudioObjectUnknown
        else { return nil }
        var uid: Unmanaged<CFString>?
        var address = address(kAudioDevicePropertyDeviceUID)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr,
            let string = uid?.takeRetainedValue() as String?
        else { return nil }
        return string
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<Value: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: inout Value
    ) -> OSStatus {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
    }

    fileprivate static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw SystemAudioTapError.status(status) }
    }

    private static func code(_ error: any Error) -> Int {
        if case .status(let status) = error as? SystemAudioTapError { return Int(status) }
        return (error as NSError).code
    }

    // MARK: Time

    private func now() -> Double {
        Double(timebase.nanoseconds(mach_absolute_time())) / 1e9
    }

    private func ticks(seconds: Double) -> UInt64 {
        UInt64((seconds * 1e9 * Double(timebase.denom) / Double(max(timebase.numer, 1))).rounded())
    }

    private func seconds(from start: UInt64, to end: UInt64) -> Double {
        Double(Int64(bitPattern: end &- start)) * Double(timebase.numer) / Double(max(timebase.denom, 1)) / 1e9
    }
}

extension SystemAudioTap {
    /// The live self-probe (add-meeting-capture D3): a private tap on Halo's own process only, muted so nothing
    /// reaches the speakers, while Halo plays a quiet 1 s tone into it. The IO block only counts buffers and
    /// non-zero samples. The first start of the tap's aggregate device is what asks for System Audio Recording.
    public struct Probe: TapProbeRunner {
        /// How long the tone plays and the tap is read.
        public var duration: Duration

        public init(duration: Duration = .seconds(1)) {
            self.duration = duration
        }

        /// Counters the IO block writes without a lock.
        private final class Counts: Sendable {
            let buffers = Atomic<Int>(0)
            let nonZero = Atomic<Int>(0)
        }

        public func run() async throws -> TapProbeReading {
            guard let process = CoreAudioProcessList.ownProcessObject() else {
                throw SystemAudioTapError.noProcessObject
            }
            guard let outputUID = SystemAudioTap.defaultOutputUID() else { throw SystemAudioTapError.noOutputDevice }
            let description = CATapDescription(stereoMixdownOfProcesses: [process])
            description.name = "Halo Meeting Audio Check"
            description.uuid = UUID()
            description.isPrivate = true
            description.muteBehavior = .muted
            var tapID = AudioObjectID(kAudioObjectUnknown)
            try SystemAudioTap.check(AudioHardwareCreateProcessTap(description, &tapID))
            defer { AudioHardwareDestroyProcessTap(tapID) }
            var format = AudioStreamBasicDescription()
            try SystemAudioTap.check(SystemAudioTap.read(kAudioTapPropertyFormat, of: tapID, into: &format))
            var aggregateID = AudioObjectID(kAudioObjectUnknown)
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Halo Meeting Audio Check",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]
                ],
            ]
            try SystemAudioTap.check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregateID))
            defer { AudioHardwareDestroyAggregateDevice(aggregateID) }
            let counts = Counts()
            var created: AudioDeviceIOProcID?
            let queue = DispatchQueue(label: "halo.system-audio.probe", qos: .userInteractive)
            try SystemAudioTap.check(
                AudioDeviceCreateIOProcIDWithBlock(
                    &created, aggregateID, queue, Self.countingBlock(counts, tapChannels: Int(format.mChannelsPerFrame))
                ))
            guard let procID = created else { throw SystemAudioTapError.status(kAudioHardwareUnspecifiedError) }
            defer { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            try SystemAudioTap.check(AudioDeviceStart(aggregateID, procID))
            defer { AudioDeviceStop(aggregateID, procID) }
            let tone = try Self.playTone()
            defer { tone.stop() }
            try await Task.sleep(for: duration + .milliseconds(200))
            return TapProbeReading(
                buffers: counts.buffers.load(ordering: .relaxed),
                nonZeroSamples: counts.nonZero.load(ordering: .relaxed))
        }

        /// The probe's IO block: counts buffers and the tap's non-zero samples, never a microphone stream of the
        /// output device (which would read as a false grant). No lock, allocation, logging or await.
        private nonisolated static func countingBlock(_ counts: Counts, tapChannels: Int) -> AudioDeviceIOBlock {
            { _, input, _, _, _ in
                counts.buffers.add(1, ordering: .relaxed)
                let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                var nonZero = 0
                for index in SystemAudioTap.tapBuffers(in: list, channels: tapChannels) {
                    let buffer = list[index]
                    guard let data = buffer.mData else { continue }
                    let samples = data.assumingMemoryBound(to: Float.self)
                    for index in 0..<(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size) where samples[index] != 0 {
                        nonZero += 1
                    }
                }
                if nonZero > 0 { counts.nonZero.add(nonZero, ordering: .relaxed) }
            }
        }

        /// A quiet 440 Hz tone (-40 dBFS) from Halo's own process; the muted tap keeps it off the speakers.
        private static func playTone() throws -> AVAudioEngine {
            let engine = AVAudioEngine()
            let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
            guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
                throw SystemAudioTapError.noOutputDevice
            }
            let source = AVAudioSourceNode(format: format, renderBlock: toneBlock(rate: rate))
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: format)
            try engine.start()
            return engine
        }

        private nonisolated static func toneBlock(rate: Double) -> AVAudioSourceNodeRenderBlock {
            { _, timestamp, frameCount, output in
                let start = timestamp.pointee.mSampleTime
                for buffer in UnsafeMutableAudioBufferListPointer(output) {
                    guard let data = buffer.mData else { continue }
                    let samples = data.assumingMemoryBound(to: Float.self)
                    for frame in 0..<Int(frameCount) {
                        samples[frame] = Float(sin(2 * .pi * 440 * (start + Double(frame)) / rate)) * 0.01
                    }
                }
                return noErr
            }
        }
    }
}
