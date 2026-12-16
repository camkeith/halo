import AVFoundation
import CoreAudio
import Foundation
import Testing

@testable import HaloPlatform

@Suite struct StagingRingTests {
    @Test func oneChannelIsCopiedAsIs() {
        let ring = StagingRing(sampleRate: 48_000)
        let samples: [Float] = [0.25, -0.5, 1, 0]
        #expect(stage(ring, channels: [samples], hostTime: 7))
        var batch = StagedBatch()
        ring.read(into: &batch)
        #expect(batch.samples == samples)
        #expect(batch.cycles == [StagedCycle(hostTime: 7, frameCount: 4)])
    }

    @Test func twoChannelsAreAveraged() {
        let ring = StagingRing(sampleRate: 48_000)
        #expect(stage(ring, channels: [[1, 1, 0], [0.5, -1, 0]], hostTime: 1))
        var batch = StagedBatch()
        ring.read(into: &batch)
        #expect(batch.samples == [0.75, 0, 0])
    }

    @Test func eightChannelsAreAveraged() {
        let ring = StagingRing(sampleRate: 48_000)
        let channels = (0..<8).map { channel in [Float](repeating: Float(channel), count: 16) }
        #expect(stage(ring, channels: channels, hostTime: 1))
        var batch = StagedBatch()
        ring.read(into: &batch)
        #expect(batch.samples == [Float](repeating: 3.5, count: 16))
    }

    @Test func wrapReadsEverySampleInOrder() {
        let ring = StagingRing(sampleRate: 48_000)
        var batch = StagedBatch()
        var received: [Float] = []
        var hostTimes: [UInt64] = []
        let total = 168_000  // 3.5 s
        var next = 0
        var cycle: UInt64 = 0
        while next < total {
            let count = min(512, total - next)
            let samples = (next..<(next + count)).map { Float($0) }
            #expect(stage(ring, channels: [samples], hostTime: cycle))
            next += count
            cycle += 1
            if cycle % 10 == 0 {
                ring.read(into: &batch)
                received += batch.samples
                hostTimes += batch.cycles.map(\.hostTime)
            }
        }
        ring.read(into: &batch)
        received += batch.samples
        hostTimes += batch.cycles.map(\.hostTime)
        #expect(received == (0..<total).map { Float($0) })
        #expect(hostTimes == Array(0..<cycle))
        #expect(ring.overruns == 0)
    }

    @Test func heldDrainDropsWholeCycles() {
        let ring = StagingRing(sampleRate: 48_000)
        var written = 0
        var dropped = 0
        for cycle in 0..<150 {  // 1.5 s of 480-frame cycles into a 1 s ring
            let samples = (0..<480).map { Float(cycle * 480 + $0) }
            if stage(ring, channels: [samples], hostTime: UInt64(cycle)) {
                written += 1
            } else {
                dropped += 1
            }
        }
        #expect(written == 100)
        #expect(dropped == 50)
        #expect(ring.overruns == dropped)
        var batch = StagedBatch()
        ring.read(into: &batch)
        #expect(batch.samples == (0..<48_000).map { Float($0) })
        #expect(batch.cycles.map(\.hostTime) == (0..<100).map { UInt64($0) })
    }

    @Test func resetZeroesEverySample() {
        let ring = StagingRing(sampleRate: 48_000)
        for cycle in 0..<50 {
            stage(ring, channels: [[Float](repeating: 0.5, count: 512)], hostTime: UInt64(cycle))
        }
        #expect(ring.storageSnapshot().contains { $0 != 0 })
        ring.reset()
        #expect(ring.storageSnapshot().allSatisfy { $0 == 0 })
        #expect(ring.overruns == 0)
        var batch = StagedBatch()
        ring.read(into: &batch)
        #expect(batch.samples.isEmpty)
        #expect(batch.cycles.isEmpty)
    }

    @Test func anAggregatesMicrophoneStreamNeverReachesTheTapsMix() {
        let ring = StagingRing(sampleRate: 48_000)
        let mic = [Float](repeating: 0.9, count: 4)
        let left = [Float](repeating: 0.2, count: 4)
        let right = [Float](repeating: 0.4, count: 4)
        let written = withBufferList([mic, left, right]) { list, frames in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            let tap = SystemAudioTap.tapBuffers(in: buffers, channels: 2)
            #expect(tap == 1..<3)
            return ring.write(channels: list, frameCount: frames, hostTime: 1, buffers: tap)
        }
        #expect(written)
        var batch = StagedBatch()
        ring.read(into: &batch)
        #expect(batch.samples.count == 4)
        #expect(batch.samples.allSatisfy { abs($0 - 0.3) < 1e-6 })
        // With no microphone stream, the tap is the whole list.
        withBufferList([left, right]) { list, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            #expect(SystemAudioTap.tapBuffers(in: buffers, channels: 2) == 0..<2)
        }
    }

    @Test func receiverStagesCyclesInOrderAndSignals() throws {
        var semaphore: semaphore_t = 0
        try #require(semaphore_create(mach_task_self_, &semaphore, SYNC_POLICY_FIFO, 0) == KERN_SUCCESS)
        defer { semaphore_destroy(mach_task_self_, semaphore) }
        let ring = StagingRing(sampleRate: 48_000)
        let receiver = StagingRing.receiver(writingInto: ring, signalling: semaphore)
        let before = mach_absolute_time()
        for cycle in 0..<5 {
            let samples = (0..<512).map { Float(cycle * 512 + $0) }
            let status = withBufferList([samples, samples]) { list, frames in
                var stamp = AudioTimeStamp()
                // Cycle 3 carries no valid host time, so the receiver stamps it with the current time.
                if cycle != 3 {
                    stamp.mHostTime = UInt64(1_000 + cycle)
                    stamp.mFlags = .hostTimeValid
                }
                return receiver(&stamp, AVAudioFrameCount(frames), list)
            }
            #expect(status == noErr)
        }
        #expect(
            withBufferList([[]]) { list, _ in
                var stamp = AudioTimeStamp()
                return receiver(&stamp, 0, list)
            } == noErr)

        var batch = StagedBatch()
        ring.read(into: &batch)
        #expect(batch.samples == (0..<2_560).map { Float($0) })
        #expect(batch.cycles.map(\.frameCount) == [512, 512, 512, 512, 512])
        #expect(batch.cycles.map(\.hostTime)[0..<3] == [1_000, 1_001, 1_002])
        #expect(batch.cycles[3].hostTime >= before)
        #expect(batch.cycles[4].hostTime == 1_004)
        // One signal per non-empty cycle, none for the empty call.
        let zero = mach_timespec_t(tv_sec: 0, tv_nsec: 0)
        for _ in 0..<5 { #expect(semaphore_timedwait(semaphore, zero) == KERN_SUCCESS) }
        #expect(semaphore_timedwait(semaphore, zero) == KERN_OPERATION_TIMED_OUT)
    }
}

/// Writes deinterleaved channels through the ring's realtime path, as the sink block does.
@discardableResult
func stage(_ ring: StagingRing, channels: [[Float]], hostTime: UInt64) -> Bool {
    withBufferList(channels) { list, frames in
        ring.write(channels: list, frameCount: frames, hostTime: hostTime)
    }
}

/// Builds a deinterleaved `AudioBufferList` (one buffer per channel) for the duration of `body`.
func withBufferList<Result>(
    _ channels: [[Float]], _ body: (UnsafePointer<AudioBufferList>, Int) -> Result
) -> Result {
    let frames = channels.first?.count ?? 0
    let list = AudioBufferList.allocate(maximumBuffers: channels.count)
    var storages: [UnsafeMutablePointer<Float>] = []
    for (index, channel) in channels.enumerated() {
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: max(1, channel.count))
        storage.initialize(from: channel, count: channel.count)
        storages.append(storage)
        list[index] = AudioBuffer(
            mNumberChannels: 1, mDataByteSize: UInt32(channel.count * MemoryLayout<Float>.size),
            mData: UnsafeMutableRawPointer(storage))
    }
    defer {
        for storage in storages { storage.deallocate() }
        free(list.unsafeMutablePointer)
    }
    return body(UnsafePointer(list.unsafePointer), frames)
}
