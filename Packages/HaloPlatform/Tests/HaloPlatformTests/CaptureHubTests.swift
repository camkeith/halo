import Darwin
import Foundation
import Testing

@testable import HaloPlatform

/// The hub over a stepped synthetic input (add-capture-hub D15): no test opens the microphone. Timing
/// assertions are order and lower bounds; any upper bound is at least 1 s (K9).
@MainActor @Suite struct CaptureHubTests {
    /// A slow ramp: the sample value is the input frame index over 1,000,000, so a delivered sample says
    /// which input frame it came from (resampling keeps a ramp).
    static let ramp: @Sendable (Int) -> Float = { Float($0) / 1_000_000 }
    static let period = HubRig.period

    /// Input frames at 48 kHz from `base` to `time`.
    static func frames(from base: UInt64, to time: UInt64) -> Double {
        milliseconds(from: base, to: time) * 48
    }

    // MARK: Demand and state (5.1)

    @Test func preparedDoesNotStartTheInput() throws {
        let rig = HubRig()
        try rig.hub.prepare()
        #expect(rig.input.builds == [nil])
        #expect(rig.input.starts == 0)
        #expect(rig.hub.diagnostics.phase == .prepared)
        #expect(!rig.hub.isRunningInput)
    }

    @Test func demandsKeepTheInputRunningUntilTheLastRelease() async throws {
        let rig = HubRig(signal: { _ in 0.5 })
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        try meter.start()
        try dictation.start()
        #expect(rig.input.starts == 1)
        await rig.step(10)
        #expect(rig.hub.diagnostics.historyEndIndex > 0)

        meter.stop()
        await rig.hub.settle()
        #expect(rig.input.isRunning)
        dictation.stop()
        await rig.hub.settle()
        #expect(!rig.input.isRunning)
        #expect(rig.input.stops == 1)
        let diagnostics = rig.hub.diagnostics
        #expect(diagnostics.phase == .prepared)
        #expect(diagnostics.historyEndIndex == 0)
        #expect(diagnostics.historyIsZero)

        // Prepared again: the next start needs no build.
        try meter.start()
        #expect(rig.input.starts == 2)
        #expect(rig.input.builds.count == 1)
    }

    @Test func aPreparedHubDoesNotWakeItsDrain() async throws {
        let rig = HubRig()
        try rig.hub.prepare()
        await rig.hub.settle()
        let before = rig.hub.drainWakes
        try await Task.sleep(for: .seconds(1))
        #expect(rig.hub.drainWakes == before)
    }

    @Test func theMeterUpdatesEveryCycle() async throws {
        let rig = HubRig(signal: { Float(sin(Double($0) * 0.06)) * 0.3 })
        let client = rig.hub.client()
        try client.start()
        await rig.step(94)
        #expect(rig.hub.diagnostics.meterUpdates >= 90)
        #expect(client.meterReading != CaptureHub.emptyReading)
        #expect(client.level > -20)
    }

    @Test func theGateHookRunsOncePerEdgeOutsideTheLock() async throws {
        let burst = 20 * 512
        let rig = HubRig(signal: { $0 >= burst ? Float(sin(Double($0) * 0.2)) * 0.5 : 0 })
        let client = rig.hub.client()
        let hub = rig.hub
        let id = client.id
        let readings = Locked<[CaptureMeterReading]>([])
        // The hook reads the client's reading, which takes the hub's lock.
        client.setGateOpenedHook { readings.append(hub.meterReading(for: id)) }
        try client.start()
        await rig.step(20)
        #expect(readings.value.isEmpty)
        await rig.step(10)
        await rig.step(10)
        #expect(readings.value.count == 1)
        #expect(readings.value.first?.gateOpen == true)
    }

    @Test func aReleasedHubDeinitializesAndItsDrainExits() async throws {
        var rig: HubRig? = HubRig()
        try rig?.hub.prepare()
        let signal = try #require(rig?.hub.drainSignal)
        let hubReleased = { [weak hub = rig?.hub] in hub == nil }
        rig = nil
        #expect(await eventually { hubReleased() && signal.exited.load(ordering: .sequentiallyConsistent) })
    }

    // MARK: Readers (5.2)

    /// A meter running the input over 5 cycles that ended at most now; returns the host time the next
    /// cycle may start at (contiguous when little time passed, else a gap).
    private func runMeter(_ rig: HubRig) async throws -> UInt64 {
        let meter = rig.hub.client()
        try meter.start()
        let base = mach_absolute_time() - 5 * Self.period
        await rig.step(5, hostTimes: HubRig.times(from: base))
        rig.keep(meter)
        return base + 5 * Self.period
    }

    @Test func aReaderJoiningARunningInputStartsAtItsInstant() async throws {
        let rig = HubRig(signal: Self.ramp)
        let resume = try await runMeter(rig)
        let dictation = rig.hub.client(role: .dictation)
        let before = mach_absolute_time()
        // The next cycles start up to two cycles before the instant, so it falls inside one of them.
        let base = max(resume, before - 2 * Self.period)
        try dictation.start()
        let after = mach_absolute_time()
        let recording = Recording(dictation.beginRecording())
        await rig.step(40, hostTimes: HubRig.times(from: base))
        dictation.stop()
        let samples = await recording.all()

        let first = try #require(samples.first)
        let frame = Double(first) * 1_000_000 - 5 * 512
        // Within one 16 kHz sample (3 input frames) of the start instant.
        #expect(frame >= Self.frames(from: base, to: before) - 3)
        #expect(frame <= Self.frames(from: base, to: after) + 3)
        let firstBuffer = try #require(dictation.firstBufferHostTime)
        #expect(milliseconds(from: before, to: firstBuffer) >= -0.07)
        #expect(milliseconds(from: after, to: firstBuffer) <= 512 / 48.0)
    }

    @Test func aToneThatEndedBeforeTheStartNeverReachesTheReader() async throws {
        let rig = HubRig(signal: { $0 < 10 * 512 ? Float(sin(Double($0) * 0.13)) * 0.5 : 0 })
        let meter = rig.hub.client()
        try meter.start()
        // The tone ends 30 cycles (320 ms) before the cycles below were captured.
        await rig.step(40, hostTimes: HubRig.times(from: mach_absolute_time() - 40 * Self.period))
        let dictation = rig.hub.client(role: .dictation)
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        await rig.step(20, hostTimes: HubRig.times(from: mach_absolute_time()))
        dictation.stop()
        let samples = await recording.all()
        #expect(!samples.isEmpty)
        #expect(samples.allSatisfy { abs($0) < 1e-4 })
    }

    /// 40 cycles captured after `start()` (host times one tick apart, so they ended about 10 ms later), the
    /// first 30 a tone and the last 10 silence that flushes the converter's look-ahead, then a wait until real
    /// time passed them.
    private func toneAfterStart(_ rig: HubRig, _ client: CaptureClient) async throws {
        try client.start()
        // Anchors are one tick apart, so they cover about a microsecond. Read after `start()` returns.
        // Read before it, and a slow `start()` (ThreadSanitizer, or a busy main thread) puts the start
        // instant after those anchors: the recording is placed past the tone and hears none of it.
        let started = mach_absolute_time()
        await rig.step(40, hostTimes: { started + 1 + UInt64($0) })
        while milliseconds(from: started + 40 + Self.period, to: mach_absolute_time()) < 30 {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static let earlyTone: @Sendable (Int) -> Float = { $0 < 30 * 512 ? Float(sin(Double($0) * 0.13)) * 0.5 : 0 }

    /// Try it's pattern: the step started the client long before the press, and each press starts it again and
    /// records. Neither recording receives audio from before its own press.
    @Test func aPressOnAStartedClientGetsNoEarlierAudio() async throws {
        let rig = HubRig(signal: Self.earlyTone)
        let client = rig.hub.client()
        try await toneAfterStart(rig, client)
        for _ in 0..<2 {
            try client.start()
            let recording = Recording(client.beginRecording())
            await rig.step(20, hostTimes: HubRig.times(from: mach_absolute_time()))
            await client.finishRecording(through: mach_absolute_time())
            let samples = await recording.all()
            #expect(!samples.isEmpty)
            #expect(samples.allSatisfy { abs($0) < 1e-4 })
        }
        #expect(rig.input.starts == 1)
    }

    /// The first recording after a `start()` begins at the start instant (the key-down keeps its first phoneme);
    /// a second one without a new `start()` begins at its own call, not at the instant the first already used.
    @Test func aSecondRecordingWithoutAStartBeginsAtItsCall() async throws {
        let rig = HubRig(signal: Self.earlyTone)
        let client = rig.hub.client()
        try await toneAfterStart(rig, client)
        let first = Recording(client.beginRecording())
        await rig.hub.settle()
        let recording = Recording(client.beginRecording())
        #expect(dbfs(await first.all()[...]) > -20)
        await rig.step(20, hostTimes: HubRig.times(from: mach_absolute_time()))
        client.stop()
        let samples = await recording.all()
        #expect(!samples.isEmpty)
        #expect(samples.allSatisfy { abs($0) < 1e-4 })
    }

    /// A dictation re-pressed while the last session's finish waits (the controller stops its client only after
    /// the finish) starts at the new key-down: the earlier utterance is not sent again.
    @Test func aRePressDuringAPendingFinishStartsAtTheNewKeyDown() async throws {
        let rig = HubRig(signal: Self.earlyTone)
        let dictation = rig.hub.client(role: .dictation)
        try dictation.start()
        // Same burst as `toneAfterStart`: stamp it after `start()` returns, so this recording's tone
        // stays after its start instant when `start()` is slow.
        let started = mach_absolute_time()
        let first = Recording(dictation.beginRecording())
        await rig.step(40, hostTimes: { started + 1 + UInt64($0) })
        // An instant no cycle covers yet, so the finish waits.
        let finishing = Task { await dictation.finishRecording(through: mach_absolute_time() + 2 * Self.period) }
        #expect(await eventually { rig.hub.diagnostics.finishing == 1 })
        while milliseconds(from: started + 40 + Self.period, to: mach_absolute_time()) < 30 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let keyDown = mach_absolute_time()
        try dictation.start()
        let second = Recording(dictation.beginRecording())
        await finishing.value
        #expect(dbfs(await first.all()[...]) > -20)
        await rig.step(20, hostTimes: HubRig.times(from: mach_absolute_time()))
        dictation.stop()
        let samples = await second.all()
        #expect(!samples.isEmpty)
        #expect(samples.allSatisfy { abs($0) < 1e-4 })
        let firstBuffer = try #require(dictation.firstBufferHostTime)
        #expect(milliseconds(from: keyDown, to: firstBuffer) >= -0.07)
    }

    /// Two recording clients over one input: each stream starts at its own instant and the samples they share
    /// are identical (one conversion).
    @Test func twoReadersGetTheSameSamplesFromTheirOwnInstants() async throws {
        let rig = HubRig(signal: Self.ramp)
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        let base = mach_absolute_time() - 2 * Self.period
        try meter.start()
        let early = Recording(meter.beginRecording())
        try await Task.sleep(for: .milliseconds(50))
        let before = mach_absolute_time()
        try dictation.start()
        let after = mach_absolute_time()
        let late = Recording(dictation.beginRecording())
        // Feed about 500 ms after the second start, plus lookahead for output the shared converter can buffer.
        let cycles = Int(Self.frames(from: base, to: after) / 512) + 47 + 12
        await rig.step(cycles, hostTimes: HubRig.times(from: base))
        let drained = rig.hub.diagnostics.meterUpdates
        #expect(drained == cycles)
        #expect(rig.hub.stagingRing?.overruns == 0)
        meter.stop()
        dictation.stop()
        let a = await early.all()
        let b = await late.all()
        let lateFirst = try #require(b.first)
        let frame = Double(lateFirst) * 1_000_000
        #expect(frame >= Self.frames(from: base, to: before) - 3)
        #expect(frame <= Self.frames(from: base, to: after) + 3)
        let offset = try #require(a.firstIndex(of: lateFirst))
        // The later reader started at least 45 ms (720 samples at 16 kHz) after the earlier one.
        #expect(offset >= 720)
        let shared = min(a.count - offset, b.count)
        #expect(shared > 7_500, "drained \(drained) cycles, early \(a.count), late \(b.count), offset \(offset)")
        #expect(a.dropFirst(offset).elementsEqual(b))
    }

    @Test func aBurstStartingAtTheInstantKeepsItsOnset() async throws {
        let onset = Locked(Int.max)
        let rig = HubRig(signal: { $0 >= onset.value ? Float(sin(Double($0) * 0.13)) * 0.5 : 0 })
        let resume = try await runMeter(rig)
        let dictation = rig.hub.client(role: .dictation)
        let before = mach_absolute_time()
        let base = max(resume, before - 2 * Self.period)
        onset.set(5 * 512 + Int(Self.frames(from: base, to: before)))
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        await rig.step(20, hostTimes: HubRig.times(from: base))
        dictation.stop()
        let samples = await recording.all()
        try #require(samples.count >= 160)
        #expect(dbfs(samples[0..<160]) > -20)
    }

    // MARK: Timed readers (add-meeting-capture 3.1)

    /// One 16 kHz sample in milliseconds, the tolerance of a chunk's host time.
    static let oneSample = 1_000 / 16_000.0

    /// 3 s of stepped 48 kHz cycles to a timed reader; the ramp says which input frame each sample came from.
    private func timedRun(_ rig: HubRig) async throws -> (chunks: [TimedChunk], base: UInt64) {
        let client = rig.hub.client()
        let base = mach_absolute_time() - 2 * Self.period
        try client.start()
        let recording = TimedRecording(client.beginTimedRecording())
        await rig.step(282, hostTimes: HubRig.times(from: base))
        client.stop()
        return (await recording.all(), base)
    }

    @Test func timedChunksCarryTheirFirstSampleTime() async throws {
        let rig = HubRig(signal: Self.ramp)
        let (chunks, base) = try await timedRun(rig)
        try #require(chunks.count >= 29)
        for chunk in chunks {
            let first = try #require(chunk.samples.first)
            let frame = Double(first) * 1_000_000
            let expected = base + SyntheticInput.ticks(seconds: frame / HubRig.rate)
            #expect(abs(milliseconds(from: expected, to: chunk.hostTime)) <= Self.oneSample)
        }
    }

    @Test func timedChunksAreContiguous() async throws {
        let rig = HubRig(signal: Self.ramp)
        let (chunks, _) = try await timedRun(rig)
        try #require(chunks.count >= 29)
        #expect(chunks.allSatisfy { !$0.discontinuity })
        #expect(chunks.dropLast().allSatisfy { $0.samples.count == MicrophoneCapture.chunkSize })
        for (previous, next) in zip(chunks, chunks.dropFirst()) {
            let step = milliseconds(from: previous.hostTime, to: next.hostTime)
            #expect(abs(step - Double(previous.samples.count) * Self.oneSample) <= Self.oneSample)
            #expect(next.samples.first! > previous.samples.last!)
        }
        let total = chunks.reduce(0) { $0 + $1.samples.count }
        #expect(total > 46_000 && total <= 48_000)
    }

    @Test func aRebuildMarksTheNextChunk() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let client = rig.hub.client()
        let base = mach_absolute_time() - 2 * Self.period
        try client.start()
        let recording = TimedRecording(client.beginTimedRecording())
        await rig.step(40, hostTimes: HubRig.times(from: base))
        let before = recording.chunks.count
        rig.input.changeFormat(sampleRate: HubRig.rate)
        await rig.hub.settle()
        #expect(rig.hub.diagnostics.rebuilds == [.deviceChanged])
        // The next build starts 100 ms after the last cycle ended.
        let resumed = base + 40 * Self.period + SyntheticInput.ticks(seconds: 0.1)
        await rig.step(40, hostTimes: HubRig.times(from: resumed))
        client.stop()
        let chunks = await recording.all()
        try #require(chunks.count > before + 2)
        let marked = chunks.indices.filter { chunks[$0].discontinuity }
        #expect(marked.count == 1)
        let index = try #require(marked.first)
        // A configuration change is a device change: the marked chunk says so, and only it.
        #expect(chunks.indices.filter { chunks[$0].deviceChanged } == [index])
        // Everything before the mark came from the first build, the marked chunk starts the second build.
        #expect(index > 0)
        #expect(chunks[..<index].allSatisfy { $0.hostTime < resumed })
        #expect(abs(milliseconds(from: resumed, to: chunks[index].hostTime)) <= Self.oneSample)
        let last = chunks[index - 1]
        let lastEnd = last.hostTime + SyntheticInput.ticks(seconds: Double(last.samples.count) / 16_000)
        #expect(milliseconds(from: lastEnd, to: resumed) >= 99)
    }

    // MARK: Pause (5.3)

    @Test func aPausedReaderDropsItsAudioWhileAnotherKeepsTheInput() async throws {
        let rig = HubRig(signal: Self.ramp)
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        try meter.start()
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        let base = mach_absolute_time()
        await rig.step(10, hostTimes: HubRig.times(from: base))

        dictation.pauseInput()
        let updates = rig.hub.diagnostics.meterUpdates
        // 2 s of audio while paused, stamped one tick apart so the resume instant can follow it in real
        // time without the test waiting 2 s.
        let paused = base + 10 * Self.period
        await rig.step(188, hostTimes: { paused + UInt64($0) })
        #expect(rig.hub.diagnostics.meterUpdates >= updates + 188)
        #expect(rig.input.isRunning)
        #expect(!recording.ended)
        while milliseconds(from: paused + 188, to: mach_absolute_time()) < 30 {
            try await Task.sleep(for: .milliseconds(5))
        }

        try dictation.start()
        await rig.step(10, hostTimes: HubRig.times(from: mach_absolute_time()))
        dictation.stop()
        let samples = await recording.all()
        let pausedFrames = (10 * 512 + 16)...(198 * 512 - 16)
        #expect(!samples.contains { pausedFrames.contains(Int(Double($0) * 1_000_000)) })
        // Never more than the two live windows (no paused audio leaks in). A slow runner can start the
        // resume a few 512-frame cycles late, and those cycles are correctly dropped, so the lower
        // bound allows three cycles (about 171 samples each at 16 kHz).
        let expected: Int = 2 * 1_707
        let lateCycles: Int = 3 * 171
        #expect(samples.count <= expected + 60)
        #expect(samples.count >= expected - lateCycles - 60)
        #expect(samples.last.map { Double($0) * 1_000_000 > 198 * 512 } == true)
    }

    @Test func aPausedClientReadsTheFloorWhileAnotherRuns() async throws {
        let rig = HubRig(signal: { Float(sin(Double($0) * 0.13) * (0.3 + 0.2 * sin(Double($0) / 3_000))) })
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        try meter.start()
        try dictation.start()
        await rig.step(5)
        #expect(dictation.level > MicrophoneCapture.floor)
        dictation.pauseInput()
        var levels: Set<Double> = []
        for _ in 0..<10 {
            await rig.step(4)
            #expect(dictation.level == MicrophoneCapture.floor)
            #expect(dictation.meterReading == CaptureHub.emptyReading)
            levels.insert(meter.level)
        }
        #expect(levels.count > 1)
        #expect(levels.allSatisfy { $0 > MicrophoneCapture.floor })
    }

    @Test func aPausedReaderAloneStopsTheInput() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let dictation = rig.hub.client(role: .dictation)
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        await rig.step(5)
        dictation.pauseInput()
        await rig.hub.settle()
        #expect(!rig.input.isRunning)
        #expect(rig.hub.diagnostics.historyIsZero)
        #expect(!recording.ended)
        try dictation.start()
        #expect(rig.input.starts == 2)
        dictation.stop()
        #expect(await recording.all().count > 0)
    }

    // MARK: Finish through (5.4)

    @Test func finishingThroughAnInstantHoldsExactlyTheSamplesUpToIt() async throws {
        let rig = HubRig(signal: Self.ramp)
        let dictation = rig.hub.client(role: .dictation)
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        let base = mach_absolute_time()
        let times = HubRig.times(from: base)
        await rig.step(15, hostTimes: times)
        // The instant is in cycle 15, which has not arrived: the finish waits for it.
        let instant = base + 15 * Self.period + Self.period / 2
        let finishing = Task { await dictation.finishRecording(through: instant) }
        #expect(await eventually { rig.hub.diagnostics.finishing == 1 })
        await rig.step(6, hostTimes: { times(15 + $0) })
        await finishing.value
        let samples = await recording.all()
        #expect(samples.count == Int((15 * 512 / 3.0).rounded()) + 85)
        let lastFrame = Double(samples.last ?? 0) * 1_000_000
        #expect(abs(lastFrame - Double(15 * 512 + 256)) <= 4)
    }

    @Test func anInstantInTheLastTwoMillisecondsOfACycleKeepsEverySampleUpToIt() async throws {
        let rig = HubRig(signal: Self.ramp)
        let dictation = rig.hub.client(role: .dictation)
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        let base = mach_absolute_time()
        let times = HubRig.times(from: base)
        await rig.step(15, hostTimes: times)
        // 1.5 ms before the end of cycle 15: 9.167 ms into it, 146.67 samples at 16 kHz.
        let offset = SyntheticInput.ticks(seconds: (512 - 72) / 48_000)
        let finishing = Task { await dictation.finishRecording(through: base + 15 * Self.period + offset) }
        #expect(await eventually { rig.hub.diagnostics.finishing == 1 })
        // Feed past the cutoff so the converter can release buffered samples through the instant.
        await rig.step(12, hostTimes: { times(15 + $0) })
        await finishing.value
        let samples = await recording.all()
        let expected = Int((15 * 512 / 3.0).rounded()) + 147
        #expect(rig.hub.diagnostics.historyEndIndex >= expected)
        #expect(rig.hub.stagingRing?.overruns == 0)
        #expect(samples.count == expected)
    }

    @Test func aFinishWithNoFurtherCyclesEndsAtTheDeadline() async throws {
        var timing = CaptureTiming.test
        timing.finishDeadline = .milliseconds(100)
        let rig = HubRig(timing: timing, signal: { _ in 0.25 })
        let dictation = rig.hub.client(role: .dictation)
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        let base = mach_absolute_time()
        await rig.step(5, hostTimes: HubRig.times(from: base))
        let started = ContinuousClock.now
        // An instant after the last cycle that no cycle ever covers.
        await dictation.finishRecording(through: base + 6 * Self.period)
        let samples = await recording.all()
        let elapsed = try #require(recording.endedAt) - started
        #expect(elapsed >= .milliseconds(100))
        #expect(elapsed < timingBudget(.seconds(1)))
        #expect(samples.count >= 5 * 170 - 20)
    }

    @Test func aSecondFinishOnTheSameReaderReturnsTheFirst() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let dictation = rig.hub.client(role: .dictation)
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        await rig.step(5)
        let later = mach_absolute_time() + 1_000 * Self.period
        let first = Task { await dictation.finishRecording(through: later) }
        #expect(await eventually { rig.hub.diagnostics.finishing == 1 })
        let second = Task { await dictation.finishRecording(through: later) }
        await first.value
        dictation.stop()
        await second.value
        #expect(await recording.all().count > 0)
    }

    @Test func aPausedReaderFinishesAtOnce() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        try meter.start()
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        await rig.step(5)
        dictation.pauseInput()
        let started = ContinuousClock.now
        await dictation.finishRecording(through: mach_absolute_time())
        #expect(ContinuousClock.now - started < timingBudget(.seconds(1)))
        #expect(await recording.all().count > 0)
    }

    // MARK: Selection (5.5)

    @Test func aSelectionDuringARecordingWaitsForItsEnd() async throws {
        let rig = HubRig()
        let dictation = rig.hub.client(role: .dictation)
        let events = EventLog(dictation.events)
        dictation.select(deviceUID: "A")
        try dictation.prepare()
        try dictation.start()
        _ = dictation.beginRecording()
        dictation.select(deviceUID: "B")
        await rig.step(3)
        #expect(rig.input.builds == [1])
        dictation.stop()
        #expect(rig.input.builds == [1, 2])
        #expect(await eventually { events.all == [.deviceChanged] })
        #expect(rig.hub.diagnostics.rebuilds == [.selection])
    }

    @Test func aSelectionWhileIdleRebuildsAtOnce() async throws {
        let rig = HubRig()
        let dictation = rig.hub.client(role: .dictation)
        let meter = rig.hub.client()
        let events = EventLog(meter.events)
        dictation.select(deviceUID: "A")
        try dictation.prepare()
        dictation.select(deviceUID: "B")
        #expect(rig.input.builds == [1, 2])
        #expect(await eventually { events.all == [.deviceChanged] })
    }

    @Test func aMeterCannotMoveTheDictationDevice() async throws {
        let rig = HubRig()
        let dictation = rig.hub.client(role: .dictation)
        let meter = rig.hub.client()
        let dictationEvents = EventLog(dictation.events)
        let meterEvents = EventLog(meter.events)
        dictation.select(deviceUID: "A")
        try dictation.prepare()
        meter.select(deviceUID: "B")
        try meter.prepare()
        #expect(rig.input.builds == [1])
        try dictation.start()
        _ = dictation.beginRecording()
        #expect(rig.input.builds == [1])
        #expect(await dictationEvents.settled().isEmpty)
        #expect(await meterEvents.settled().isEmpty)
    }

    @Test func selectingTheSameDeviceAgainDoesNothing() async throws {
        let rig = HubRig()
        let dictation = rig.hub.client(role: .dictation)
        let events = EventLog(dictation.events)
        dictation.select(deviceUID: "A")
        try dictation.prepare()
        dictation.select(deviceUID: "A")
        try dictation.prepare()
        #expect(rig.input.builds == [1])
        #expect(await events.settled().isEmpty)
    }

    @Test func withoutADictationClientAMeterSelects() throws {
        let rig = HubRig()
        let meter = rig.hub.client()
        meter.select(deviceUID: "A")
        try meter.prepare()
        meter.select(deviceUID: "B")
        #expect(rig.input.builds == [1, 2])
    }

    // MARK: Always-on's standing reader (add-always-on 3.1, 3.2)

    /// Only Always-on reads: a device change is applied at once and its reader gets the next chunk marked.
    @Test func aStandingReaderNeverHoldsADeviceChange() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let dictation = rig.hub.client(role: .dictation)
        let standing = rig.hub.client(role: .standing)
        dictation.select(deviceUID: "A")
        let base = mach_absolute_time() - 2 * Self.period
        try standing.start()
        let recording = TimedRecording(standing.beginTimedRecording())
        await rig.step(40, hostTimes: HubRig.times(from: base))
        #expect(rig.input.builds == [1])
        dictation.select(deviceUID: "B")
        #expect(rig.input.builds == [1, 2])
        #expect(rig.hub.diagnostics.rebuilds == [.selection])
        #expect(rig.hub.isRunningInput)
        let resumed = base + 40 * Self.period + SyntheticInput.ticks(seconds: 0.1)
        await rig.step(40, hostTimes: HubRig.times(from: resumed))
        standing.stop()
        let chunks = await recording.all()
        let marked = chunks.indices.filter { chunks[$0].discontinuity }
        #expect(marked.count == 1)
        let index = try #require(marked.first)
        #expect(chunks.indices.filter { chunks[$0].deviceChanged } == [index])
        #expect(index > 0)
        #expect(abs(milliseconds(from: resumed, to: chunks[index].hostTime)) <= Self.oneSample)
    }

    /// A `coreaudiod` restart rebuilds the same device: the next chunk is a discontinuity, not a device change, so
    /// Always-on keeps its gate's floor.
    @Test func aServiceRestartMarksADiscontinuityButNoDeviceChange() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let standing = rig.hub.client(role: .standing)
        let base = mach_absolute_time() - 2 * Self.period
        try standing.start()
        let recording = TimedRecording(standing.beginTimedRecording())
        await rig.step(40, hostTimes: HubRig.times(from: base))
        rig.input.onConfigurationChange?(.serviceRestarted)
        await rig.hub.settle()
        #expect(rig.hub.diagnostics.rebuilds == [.serviceRestarted])
        let resumed = base + 40 * Self.period + SyntheticInput.ticks(seconds: 0.1)
        await rig.step(40, hostTimes: HubRig.times(from: resumed))
        standing.stop()
        let chunks = await recording.all()
        #expect(chunks.filter(\.discontinuity).count == 1)
        #expect(!chunks.contains { $0.deviceChanged })
    }

    /// The default input changes while a paused standing reader keeps its recording: the rebuild in `prepare` marks
    /// the reader's next chunk a device change, so Always-on learns the new room.
    @Test func aPreparedRebuildOnANewDefaultMarksAPausedStandingReader() async throws {
        let current = Locked<UInt32>(9)
        let input = SyntheticInput(sampleRate: HubRig.rate, signal: { _ in 0.25 })
        let hub = CaptureHub(
            input: input, timing: .test,
            devices: CaptureDevices(resolve: { _ in nil }, defaultInput: { current.value }))
        let standing = hub.client(role: .standing)
        try standing.start()
        let recording = TimedRecording(standing.beginTimedRecording())
        input.deliver(cycles: 20)
        await hub.settle()
        standing.pauseInput()
        await hub.settle()
        #expect(!input.isRunning)
        current.set(10)
        try standing.prepare()
        // The default device is built unpinned, so the rebuild shows in the reasons.
        #expect(input.builds == [nil, nil])
        #expect(hub.diagnostics.rebuilds == [.deviceChanged])
        try standing.start()
        input.deliver(cycles: 20)
        await hub.settle()
        standing.stop()
        let chunks = await recording.all()
        let marked = chunks.indices.filter { chunks[$0].deviceChanged }
        #expect(marked.count == 1)
        let index = try #require(marked.first)
        #expect(index > 0)
        #expect(chunks[index].discontinuity)
    }

    @Test func aDictationReaderStillHoldsADeviceChangeBesideAStandingOne() async throws {
        let rig = HubRig()
        let dictation = rig.hub.client(role: .dictation)
        let standing = rig.hub.client(role: .standing)
        dictation.select(deviceUID: "A")
        try standing.start()
        _ = standing.beginTimedRecording()
        try dictation.start()
        _ = dictation.beginRecording()
        dictation.select(deviceUID: "B")
        await rig.step(3)
        #expect(rig.input.builds == [1])
        dictation.stop()
        #expect(rig.input.builds == [1, 2])
        standing.stop()
    }

    @Test func aStandingClientNeverSelects() throws {
        let rig = HubRig()
        let standing = rig.hub.client(role: .standing)
        standing.select(deviceUID: "A")
        try standing.prepare()
        #expect(rig.input.builds == [nil])
        standing.select(deviceUID: "B")
        #expect(rig.input.builds == [nil])
    }

    @Test func deliveryOrderIsDictationStandardStanding() {
        let roles: [CaptureRole?] = [.standing, .standard, nil, .dictation]
        #expect(roles.sorted { CaptureHub.rank($0) < CaptureHub.rank($1) }.first == .dictation)
        #expect(CaptureHub.rank(.dictation) < CaptureHub.rank(.standard))
        #expect(CaptureHub.rank(.standard) < CaptureHub.rank(.standing))
    }

    /// Real readers in one pass: the dictation reader first, then a meter, then Always-on, whatever order the
    /// clients were made in.
    @Test func realReadersAreDeliveredDictationFirstAndStandingLast() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        rig.hub.recordDeliveryOrder()
        let standing = rig.hub.client(role: .standing)
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        try standing.start()
        _ = standing.beginTimedRecording()
        try meter.start()
        _ = meter.beginRecording()
        try dictation.start()
        _ = dictation.beginRecording()
        await rig.step(10)
        #expect(rig.hub.lastDeliveredRoles == [.dictation, .standard, .standing])
        dictation.stop()
        meter.stop()
        standing.stop()
    }

    /// The sleep seam is only ever called on the drain thread, the last call too: a released hub's drain puts the
    /// value back as it exits.
    @Test func aReleasedHubGivesTheSleepValueBackOnTheDrainThread() async throws {
        let calls = Locked<[String]>([])
        let input = SyntheticInput(sampleRate: HubRig.rate)
        var hub: CaptureHub? = CaptureHub(
            input: input, timing: .test, devices: HubRig.devices,
            sleepingAllowed: { calls.append("\($0) \(Thread.current.name ?? "")") })
        var standing = hub?.client(role: .standing)
        try standing?.start()
        await hub?.settle()
        #expect(calls.value == ["true halo.capture"])
        let signal = try #require(hub?.drainSignal)
        // The demand stays: the hub goes while it still lets the Mac sleep.
        standing = nil
        hub = nil
        #expect(await eventually { signal.exited.load(ordering: .sequentiallyConsistent) })
        #expect(calls.value == ["true halo.capture", "false halo.capture"])
    }

    /// The Mac may sleep only while Always-on is the only demand; any other demand puts the value back.
    @Test func theMacMaySleepOnlyWhileStandingIsTheOnlyDemand() async throws {
        let calls = Locked<[Bool]>([])
        let input = SyntheticInput(sampleRate: HubRig.rate)
        let hub = CaptureHub(
            input: input, timing: .test, devices: HubRig.devices, sleepingAllowed: { calls.append($0) })
        let standing = hub.client(role: .standing)
        let meter = hub.client()
        let dictation = hub.client(role: .dictation)
        try meter.start()
        await hub.settle()
        meter.stop()
        await hub.settle()
        #expect(calls.value.isEmpty)
        try standing.start()
        await hub.settle()
        #expect(calls.value == [true])
        try dictation.start()
        await hub.settle()
        #expect(calls.value == [true, false])
        dictation.pauseInput()
        await hub.settle()
        #expect(calls.value == [true, false, true])
        try meter.start()
        await hub.settle()
        meter.stop()
        await hub.settle()
        #expect(calls.value == [true, false, true, false, true])
        standing.stop()
        await hub.settle()
        #expect(calls.value == [true, false, true, false, true, false])
        #expect(!hub.isRunningInput)
    }

    @Test func aLostDeviceGivesTheSleepValueBack() async throws {
        let calls = Locked<[Bool]>([])
        let input = SyntheticInput(sampleRate: HubRig.rate)
        let hub = CaptureHub(
            input: input, timing: .test, devices: HubRig.devices, sleepingAllowed: { calls.append($0) })
        let standing = hub.client(role: .standing)
        try standing.start()
        await hub.settle()
        #expect(calls.value == [true])
        input.failBuilds(with: MicrophoneCaptureError.noInputDevice)
        input.changeFormat(sampleRate: HubRig.rate)
        await hub.settle()
        #expect(calls.value == [true, false])
    }

    // MARK: Lifecycle (5.6)

    @Test func sleepTearsDownAndWakeRestartsForADemandingClient() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        try meter.start()
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        await rig.step(5)
        let ring = try #require(rig.hub.stagingRing)
        #expect(ring.storageSnapshot().contains { $0 != 0 })
        rig.hub.systemWillSleep()
        #expect(!rig.input.isRunning)
        #expect(rig.input.tearDowns == 1)
        #expect(rig.hub.diagnostics.phase == .asleep)
        #expect(rig.hub.diagnostics.historyIsZero)
        #expect(ring.storageSnapshot().allSatisfy { $0 == 0 })
        #expect(!recording.ended)

        rig.hub.systemDidWake()
        #expect(rig.input.builds.count == 2)
        #expect(rig.input.isRunning)
        let updates = rig.hub.diagnostics.meterUpdates
        await rig.step(5)
        #expect(rig.hub.diagnostics.meterUpdates == updates + 5)
        dictation.stop()
        meter.stop()
    }

    @Test func aWakeDoesNotBuildAHubThatWasNeverBuilt() {
        let rig = HubRig()
        rig.hub.systemWillSleep()
        rig.hub.systemDidWake()
        #expect(rig.input.builds.isEmpty)
        #expect(rig.hub.diagnostics.phase == .off)
    }

    @Test func aFormatChangeKeepsReadersOpenAt16kHz() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        let meterEvents = EventLog(meter.events)
        let dictationEvents = EventLog(dictation.events)
        try meter.start()
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        // The meter started the input, so the default host times begin at that earlier start. How long
        // the dictation's start waits after that is scheduling, and the reader trims that prefix as
        // pre-roll. Stamp both segments after the reader exists. 256 frames at 24 kHz last as long as
        // 512 at 48 kHz.
        let origin = mach_absolute_time()
        await rig.step(6, hostTimes: HubRig.times(from: origin))
        let ring = try #require(rig.hub.stagingRing)
        rig.input.changeFormat(sampleRate: 24_000)
        await rig.hub.settle()
        // The old build's staging ring was zeroed before it was dropped (D5).
        #expect(ring.storageSnapshot().allSatisfy { $0 == 0 })
        #expect(rig.input.builds.count == 2)
        #expect(rig.hub.diagnostics.rebuilds == [.formatChanged])
        #expect(rig.input.isRunning)
        #expect(!recording.ended)
        await rig.step(12, samples: 256, hostTimes: HubRig.times(from: origin + 6 * HubRig.period))
        dictation.stop()
        let samples = await recording.all()
        // 6 cycles of 512 at 48 kHz and 12 of 256 at 24 kHz, both as 16 kHz. The rebuild flushes the
        // 48 kHz converter. The meter keeps the input running, so the 24 kHz converter is not flushed
        // and holds at most 11 samples (measured for every input length at these rates). One cycle is
        // about 171 samples at 16 kHz, so a dropped cycle still fails.
        let expected = 1_024 + 2_048
        #expect(samples.count >= expected - 11)
        #expect(samples.count <= expected)
        #expect(await eventually { meterEvents.all == [.deviceChanged] && dictationEvents.all == [.deviceChanged] })
    }

    @Test func aLostDeviceStopsAndTellsEveryClient() async throws {
        let rig = HubRig()
        let meter = rig.hub.client()
        let dictation = rig.hub.client(role: .dictation)
        let meterEvents = EventLog(meter.events)
        let dictationEvents = EventLog(dictation.events)
        try meter.start()
        rig.input.failBuilds(with: MicrophoneCaptureError.noInputDevice)
        rig.input.changeFormat(sampleRate: 48_000)
        await rig.hub.settle()
        #expect(!rig.input.isRunning)
        #expect(rig.hub.diagnostics.phase == .off)
        #expect(await eventually { meterEvents.all == [.noInputDevice] && dictationEvents.all == [.noInputDevice] })
        #expect(meter.level == MicrophoneCapture.floor)
    }

    @Test func aServiceRestartRebuildsTheInput() async throws {
        let rig = HubRig()
        let meter = rig.hub.client()
        let events = EventLog(meter.events)
        try meter.start()
        await rig.step(2)
        rig.input.onConfigurationChange?(.serviceRestarted)
        await rig.hub.settle()
        #expect(rig.input.builds.count == 2)
        #expect(rig.hub.diagnostics.rebuilds == [.serviceRestarted])
        #expect(rig.input.isRunning)
        #expect(await events.settled().isEmpty)
    }

    @Test func aStallRebuildsTheInput() async throws {
        var timing = CaptureTiming.test
        timing.stallTimeout = .milliseconds(40)
        timing.stallRepeatWindow = .zero
        let rig = HubRig(timing: timing)
        let meter = rig.hub.client()
        let events = EventLog(meter.events)
        try meter.start()
        // A stepped input delivers nothing between steps: after this cycle it stalls.
        await rig.step(1)
        #expect(await eventually { rig.hub.diagnostics.rebuilds.first == .stalled })
        #expect(rig.input.isRunning)
        meter.stop()
        await rig.hub.settle()
        #expect(rig.input.builds.count == 2)
        #expect(rig.hub.diagnostics.rebuilds == [.stalled])
        #expect(await events.settled().isEmpty)
    }

    @Test func aSecondStallWithinTheWindowStopsTheInput() async throws {
        var timing = CaptureTiming.test
        timing.stallTimeout = .milliseconds(30)
        timing.stallRepeatWindow = .seconds(10)
        let rig = HubRig(timing: timing)
        let dictation = rig.hub.client(role: .dictation)
        let events = EventLog(dictation.events)
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        // A stepped input delivers nothing between steps, so each step is followed by a stall.
        await rig.step(1)
        #expect(await eventually { rig.hub.diagnostics.rebuilds == [.stalled] })
        await rig.step(1)
        #expect(await eventually { events.all == [.noInputDevice] })
        #expect(rig.hub.diagnostics.rebuilds == [.stalled])
        #expect(!rig.input.isRunning)
        #expect(!recording.ended)
        dictation.stop()
    }

    /// An input that never delivers is rebuilt once after the first-cycle timeout and stopped after the next, even
    /// when the repeat window has passed, so a dead device is reported instead of rebuilt forever.
    @Test func aRebuiltInputThatNeverDeliversStopsTheInput() async throws {
        var timing = CaptureTiming.test
        timing.stallTimeout = .milliseconds(30)
        timing.firstCycleTimeout = .milliseconds(30)
        timing.stallRepeatWindow = .zero
        let rig = HubRig(timing: timing)
        let dictation = rig.hub.client(role: .dictation)
        let events = EventLog(dictation.events)
        try dictation.start()
        #expect(await eventually { events.all == [.noInputDevice] })
        #expect(rig.hub.diagnostics.rebuilds == [.stalled])
        #expect(rig.input.starts == 2)
        #expect(!rig.input.isRunning)
        dictation.stop()
    }

    /// A start whose first cycle comes later than the stall timeout (a Bluetooth input) is a slow start, not a
    /// stall: no rebuild, no `noInputDevice`, and the recording gets audio. Paced in real time (standard timing,
    /// 700 ms to the first frame), as the review's probe was.
    @Test func aSlowFirstCycleIsNotAStall() async throws {
        let pacing = SyntheticInput.Pacing(framesPerCycle: 512, startDelay: .milliseconds(700))
        let input = SyntheticInput(pacing: pacing, signal: { _ in 0.5 })
        let hub = CaptureHub(input: input, timing: .standard, devices: HubRig.devices)
        let dictation = hub.client(role: .dictation)
        let events = EventLog(dictation.events)
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        #expect(await eventually { recording.samples.count >= MicrophoneCapture.chunkSize })
        #expect(hub.diagnostics.rebuilds.isEmpty)
        #expect(input.starts == 1)
        #expect(hub.isRunningInput)
        #expect(await events.settled().isEmpty)
        dictation.stop()
        _ = await recording.all()
    }

    /// The retry runs on the drain after the delay, so the caller (the hotkey path) returns at once.
    @Test func aFailedStartIsRetriedOnceOffTheCaller() async throws {
        var timing = CaptureTiming.test
        timing.startRetryDelay = .seconds(1)
        let rig = HubRig(timing: timing)
        let meter = rig.hub.client()
        rig.input.failNextStart(with: NSError(domain: "test", code: 1_234))
        try meter.start()
        #expect(!rig.input.isRunning)
        #expect(rig.input.starts == 1)
        #expect(await eventually { rig.input.isRunning })
        #expect(rig.input.starts == 2)
        #expect(rig.input.builds.count == 2)
        #expect(rig.hub.diagnostics.failureCodes == [1_234])
        #expect(rig.hub.diagnostics.phase == .running)
    }

    @Test func aFailedRetryTellsEveryClientTheDeviceIsGone() async throws {
        let rig = HubRig()
        let meter = rig.hub.client()
        let events = EventLog(meter.events)
        try meter.prepare()
        rig.input.failNextStart(with: NSError(domain: "test", code: 1_234))
        rig.input.failBuilds(with: NSError(domain: "test", code: 5))
        try meter.start()
        #expect(await eventually { events.all == [.noInputDevice] })
        #expect(!rig.input.isRunning)
        #expect(rig.hub.diagnostics.phase == .off)
        #expect(meter.level == MicrophoneCapture.floor)
    }
}
