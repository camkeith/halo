import CoreAudio
import Darwin
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

@Suite struct SyntheticInputTests {
    /// A ring and receiver as the hub wires them; the semaphore is destroyed with the rig.
    final class Rig {
        let ring: StagingRing
        let semaphore: semaphore_t
        let receiver: CaptureReceiver

        init(sampleRate: Double = 48_000) {
            var semaphore: semaphore_t = 0
            semaphore_create(mach_task_self_, &semaphore, SYNC_POLICY_FIFO, 0)
            self.semaphore = semaphore
            ring = StagingRing(sampleRate: sampleRate)
            receiver = StagingRing.receiver(writingInto: ring, signalling: semaphore)
        }

        deinit { semaphore_destroy(mach_task_self_, semaphore) }
    }

    @Test func steppedDeliveryReachesTheReceiver() throws {
        let input = SyntheticInput(channelCount: 2, signal: { Float($0) })
        let rig = Rig()
        let format = try input.build(deviceID: 42, receiver: { _ in rig.receiver })
        #expect(format == CaptureFormat(sampleRate: 48_000, channelCount: 2))
        #expect(input.builds == [42])
        // Nothing reaches the receiver before start, as with a prepared engine.
        #expect(input.deliver(cycles: 2) == 0)
        try input.start()
        #expect(input.deliver(cycles: 3, samples: 480, hostTimes: { UInt64(100 + $0) }) == 3)
        var batch = StagedBatch()
        rig.ring.read(into: &batch)
        #expect(batch.samples == (0..<1_440).map { Float($0) })
        #expect(batch.cycles == (0..<3).map { StagedCycle(hostTime: UInt64(100 + $0), frameCount: 480) })
        input.stop()
        #expect(input.deliver(cycles: 1) == 0)
        #expect((input.starts, input.stops) == (1, 1))
    }

    @Test func stallFormatChangeAndStartFailure() throws {
        let input = SyntheticInput()
        let changes = Mutex<[CaptureInputChange]>([])
        input.onConfigurationChange = { change in changes.withLock { $0.append(change) } }
        let rig = Rig()
        _ = try input.build(deviceID: nil, receiver: { _ in rig.receiver })
        try input.start()
        input.stall()
        #expect(input.deliver(cycles: 2) == 0)
        #expect(input.isRunning)

        input.changeFormat(sampleRate: 24_000)
        #expect(changes.withLock { $0 } == [.configuration])
        input.tearDown()
        let format = try input.build(deviceID: nil, receiver: { _ in rig.receiver })
        #expect(format.sampleRate == 24_000)

        struct Wedged: Error {}
        input.failNextStart(with: Wedged())
        #expect(throws: Wedged.self) { try input.start() }
        #expect(!input.isRunning)
        try input.start()
        #expect(input.deliver(cycles: 1) == 1)
        #expect(input.tearDowns == 1)
    }

    @Test func pacedModeEmitsCyclesWithIncreasingHostTimes() async throws {
        let input = SyntheticInput(pacing: .init(framesPerCycle: 512, startDelay: .milliseconds(5)))
        let rig = Rig()
        _ = try input.build(deviceID: nil, receiver: { _ in rig.receiver })
        let started = mach_absolute_time()
        try input.start()
        var cycles: [StagedCycle] = []
        var batch = StagedBatch()
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while cycles.count < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
            rig.ring.read(into: &batch)
            cycles += batch.cycles
        }
        input.stop()
        #expect(cycles.count >= 3)
        #expect(cycles.allSatisfy { $0.frameCount == 512 })
        #expect(cycles.first.map { $0.hostTime > started } == true)
        #expect(zip(cycles, cycles.dropFirst()).allSatisfy { $0.hostTime < $1.hostTime })
    }
}
