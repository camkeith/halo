import Darwin
import Foundation
import Testing

@testable import HaloPlatform

/// One case per row of the `MicrophoneCapturing` to hub mapping (add-capture-hub D1), over a stepped
/// synthetic input.
@MainActor @Suite struct CaptureClientTests {
    @Test func selectSetsTheDeviceOnlyForDictationWhileItExists() throws {
        let rig = HubRig()
        let meter = rig.hub.client()
        meter.select(deviceUID: "B")
        try meter.prepare()
        #expect(rig.input.builds == [2])
        let dictation = rig.hub.client(role: .dictation)
        dictation.select(deviceUID: "A")
        meter.select(deviceUID: "B")
        #expect(rig.input.builds == [2, 1])
    }

    @Test func prepareBuildsWhenOffAndDoesNothingWhileRunning() throws {
        let rig = HubRig()
        let client = rig.hub.client()
        try client.prepare()
        #expect(rig.input.builds.count == 1)
        try client.start()
        try client.prepare()
        #expect(rig.input.builds.count == 1)
        #expect(rig.input.starts == 1)
    }

    @Test func startAddsADemandAndStartsTheInputOnce() throws {
        let rig = HubRig()
        let first = rig.hub.client()
        let second = rig.hub.client()
        try first.start()
        try first.start()
        try second.start()
        #expect(rig.input.starts == 1)
        #expect(rig.input.isRunning)
    }

    @Test func beginRecordingEndsAnEarlierRecording() async throws {
        let rig = HubRig()
        let client = rig.hub.client(role: .dictation)
        try client.start()
        let first = Recording(client.beginRecording())
        let second = Recording(client.beginRecording())
        _ = await first.all()
        #expect(first.ended)
        #expect(!second.ended)
        client.stop()
    }

    @Test func pauseInputRemovesTheDemandAndKeepsTheStream() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let client = rig.hub.client(role: .dictation)
        try client.start()
        let recording = Recording(client.beginRecording())
        await rig.step(3)
        client.pauseInput()
        #expect(client.level == MicrophoneCapture.floor)
        await rig.hub.settle()
        #expect(!rig.input.isRunning)
        #expect(!recording.ended)
        client.stop()
    }

    @Test func stopEndsTheRecordingWithItsPartialChunk() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let client = rig.hub.client(role: .dictation)
        try client.start()
        let recording = Recording(client.beginRecording())
        await rig.step(3)
        client.stop()
        let samples = await recording.all()
        #expect(samples.count > 400)
        #expect(samples.count < MicrophoneCapture.chunkSize)
        await rig.hub.settle()
        #expect(!rig.input.isRunning)
    }

    @Test func endRecordingEndsTheRecordingAndKeepsTheDemand() async throws {
        let rig = HubRig(signal: { _ in 0.25 })
        let client = rig.hub.client(role: .dictation)
        try client.start()
        let recording = Recording(client.beginRecording())
        await rig.step(3)
        client.endRecording()
        _ = await recording.all()
        await rig.hub.settle()
        #expect(rig.input.isRunning)
        #expect(client.level > MicrophoneCapture.floor)
        client.stop()
    }

    @Test func finishRecordingEndsAtOnceWhenTheInputIsNotRunning() async throws {
        let rig = HubRig()
        let client = rig.hub.client(role: .dictation)
        let recording = Recording(client.beginRecording())
        let started = ContinuousClock.now
        await client.finishRecording(through: mach_absolute_time())
        #expect(ContinuousClock.now - started < timingBudget(.seconds(1)))
        _ = await recording.all()
        #expect(recording.ended)
    }

    @Test func levelAndReadingFollowOnlyThisClientsDemand() async throws {
        let rig = HubRig(signal: { Float(sin(Double($0) * 0.13)) * 0.5 })
        let running = rig.hub.client()
        let idle = rig.hub.client()
        try running.start()
        await rig.step(5)
        #expect(running.level > -20)
        #expect(running.meterReading.gateOpen)
        #expect(idle.level == MicrophoneCapture.floor)
        #expect(idle.meterReading == CaptureHub.emptyReading)
    }

    @Test func inputSampleFollowsTheRunningOwnerAndStartsWithFreshMeterEvidence() async throws {
        let amplitude = Locked<Float>(0.5)
        let input = SyntheticInput(signal: { _ in amplitude.value })
        let devices = CaptureDevices(
            resolve: { ["A": 1, "B": 2][$0] }, defaultInput: { 1 },
            uid: { [1: "A", 2: "B"][$0] })
        let hub = CaptureHub(input: input, timing: .test, devices: devices)
        let dictation = hub.client(role: .dictation)
        let meter = hub.client()
        let idle = hub.client()
        defer {
            meter.stop()
            dictation.stop()
        }
        dictation.select(deviceUID: "A")
        try dictation.start()
        let recording = Recording(dictation.beginRecording())
        try meter.start()
        #expect(meter.inputSample == nil)
        #expect(input.deliver(cycles: 8) == 8)
        await hub.settle()
        let first = try #require(meter.inputSample)
        #expect(first.deviceUID == "A")
        #expect(first.level > -20)
        #expect(idle.inputSample == nil)

        meter.select(deviceUID: "B")
        #expect(meter.inputSample == first)
        dictation.select(deviceUID: "B")
        #expect(input.builds == [1])
        #expect(meter.inputSample == first)

        amplitude.set(0)
        dictation.stop()
        #expect(input.builds == [1, 2])
        #expect(meter.inputSample == nil)
        #expect(meter.level == MicrophoneCapture.floor)
        _ = await recording.all()

        #expect(input.deliver(cycles: 1) == 1)
        await hub.settle()
        let replacement = try #require(meter.inputSample)
        #expect(replacement.deviceUID == "B")
        #expect(replacement.generation == first.generation + 1)
        #expect(replacement.level == MicrophoneCapture.floor)
        #expect(dictation.inputSample == nil)

        input.changeFormat(sampleRate: 44_100)
        await hub.settle()
        #expect(meter.inputSample == nil)
        #expect(input.deliver(cycles: 1) == 1)
        await hub.settle()
        let rebuilt = try #require(meter.inputSample)
        #expect(rebuilt.deviceUID == replacement.deviceUID)
        #expect(rebuilt.generation == replacement.generation + 1)

        meter.pauseInput()
        #expect(meter.inputSample == nil)
    }

    @Test func theGateHookRunsOnlyForDemandingClients() async throws {
        let rig = HubRig(signal: { $0 >= 5 * 512 ? Float(sin(Double($0) * 0.13)) * 0.5 : 0 })
        let running = rig.hub.client()
        let idle = rig.hub.client()
        let calls = Locked<[String]>([])
        running.setGateOpenedHook { calls.append("running") }
        idle.setGateOpenedHook { calls.append("idle") }
        try running.start()
        await rig.step(10)
        #expect(calls.value == ["running"])
    }

    @Test func eventsReachEveryClient() async throws {
        let rig = HubRig()
        let dictation = rig.hub.client(role: .dictation)
        let meter = rig.hub.client()
        let dictationEvents = EventLog(dictation.events)
        let meterEvents = EventLog(meter.events)
        try meter.start()
        rig.input.changeFormat(sampleRate: 44_100)
        await rig.hub.settle()
        #expect(await eventually { dictationEvents.all == [.deviceChanged] && meterEvents.all == [.deviceChanged] })
    }

    @Test func firstBufferHostTimeIsTheFirstSampleSinceStart() async throws {
        let rig = HubRig()
        let client = rig.hub.client()
        try client.start()
        #expect(client.firstBufferHostTime == nil)
        let base = mach_absolute_time()
        await rig.step(2, hostTimes: HubRig.times(from: base))
        #expect(client.firstBufferHostTime == base)
        client.stop()
        // The stepped input can deliver samples faster than their host timestamps advance.
        try #require(await eventually { mach_absolute_time() > base + 2 * HubRig.period })
        try client.start()
        #expect(client.firstBufferHostTime == nil)
        let restart = mach_absolute_time()
        await rig.step(1, hostTimes: HubRig.times(from: restart))
        #expect(client.firstBufferHostTime == restart)
    }
}
