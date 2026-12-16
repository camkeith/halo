import CoreAudio
import Synchronization

/// One staged IO cycle: the host time of its first frame and its frame count.
struct StagedCycle: Equatable, Sendable {
    var hostTime: UInt64
    var frameCount: Int
}

/// What one drain pass read from the staging ring. The drain keeps one and reuses its capacity.
struct StagedBatch {
    var samples: [Float] = []
    var cycles: [StagedCycle] = []

    /// Zeroes every sample the reused buffer has held (its whole capacity), then empties it (D5).
    mutating func zero() {
        let capacity = samples.capacity
        samples.removeAll(keepingCapacity: true)
        samples.append(contentsOf: repeatElement(0, count: capacity))
        samples.removeAll(keepingCapacity: true)
        cycles.removeAll(keepingCapacity: true)
    }
}

/// Single-producer, single-consumer ring between the realtime sink block and the drain thread
/// (add-capture-hub D3, D14).
///
/// It holds one second of mono Float32 at the device rate and 256 cycle records. The realtime
/// block is the only writer (`write`), the drain the only reader (`read`); the write index is
/// published with a release store and read with an acquire load, so the raw storage needs no lock.
/// Storage addresses are kept as `Int` because a pointer property is not `Sendable` (D14).
final class StagingRing: Sendable {
    static let cycleCapacity = 256

    /// Samples the ring holds: one second at the device rate.
    let capacity: Int
    private let samplesAddress: Int
    private let recordsAddress: Int
    /// Cycles published by the realtime block (monotonic).
    private let writeIndex = Atomic<Int>(0)
    /// Cycles consumed by the drain (monotonic).
    private let readIndex = Atomic<Int>(0)
    private let overrunCount = Atomic<Int>(0)

    private struct Record {
        var hostTime: UInt64
        var frameCount: Int
        /// Monotonic position of the cycle's first sample.
        var start: Int
    }

    init(sampleRate: Double) {
        capacity = max(1, Int(sampleRate.rounded()))
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        samples.initialize(repeating: 0, count: capacity)
        let records = UnsafeMutablePointer<Record>.allocate(capacity: Self.cycleCapacity)
        records.initialize(repeating: Record(hostTime: 0, frameCount: 0, start: 0), count: Self.cycleCapacity)
        samplesAddress = Int(bitPattern: samples)
        recordsAddress = Int(bitPattern: records)
    }

    deinit {
        samples.deinitialize(count: capacity).deallocate()
        records.deinitialize(count: Self.cycleCapacity).deallocate()
    }

    private var samples: UnsafeMutablePointer<Float> {
        UnsafeMutablePointer<Float>(bitPattern: samplesAddress)!
    }

    private var records: UnsafeMutablePointer<Record> {
        UnsafeMutablePointer<Record>(bitPattern: recordsAddress)!
    }

    /// Whole cycles dropped because the drain was more than the ring's length behind.
    var overruns: Int { overrunCount.load(ordering: .relaxed) }

    /// Realtime side: mixes the cycle's channels to mono into the ring and publishes it. `buffers` limits the mix
    /// to those buffers of the list (a process tap's stream in an aggregate device); nil mixes every buffer.
    ///
    /// Takes no lock and allocates nothing. Returns false and counts an overrun when the whole
    /// cycle does not fit; nothing of it is written then.
    @discardableResult
    func write(
        channels: UnsafePointer<AudioBufferList>, frameCount: Int, hostTime: UInt64, buffers: Range<Int>? = nil
    ) -> Bool {
        guard frameCount > 0 else { return true }
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: channels))
        let range = (buffers ?? 0..<list.count).clamped(to: 0..<list.count)
        var channelCount = 0
        for index in range where Self.holds(list[index], frameCount: frameCount) {
            channelCount += Int(list[index].mNumberChannels)
        }
        guard channelCount > 0 else { return true }

        let write = writeIndex.load(ordering: .relaxed)
        let read = readIndex.load(ordering: .acquiring)
        let records = records
        var start = 0
        if write > 0 {
            let last = records[(write - 1) % Self.cycleCapacity]
            start = last.start + last.frameCount
        }
        let used = read == write ? 0 : start - records[read % Self.cycleCapacity].start
        guard write - read < Self.cycleCapacity, used + frameCount <= capacity else {
            overrunCount.add(1, ordering: .relaxed)
            return false
        }

        let position = start % capacity
        let head = min(frameCount, capacity - position)
        Self.mix(
            list, range, frameCount: frameCount, channelCount: channelCount, from: 0, count: head,
            into: samples + position)
        if head < frameCount {
            Self.mix(
                list, range, frameCount: frameCount, channelCount: channelCount, from: head,
                count: frameCount - head, into: samples)
        }
        records[write % Self.cycleCapacity] = Record(hostTime: hostTime, frameCount: frameCount, start: start)
        writeIndex.store(write + 1, ordering: .releasing)
        return true
    }

    /// Drain side: replaces the batch's contents with every cycle published since the last read.
    func read(into batch: inout StagedBatch) {
        batch.samples.removeAll(keepingCapacity: true)
        batch.cycles.removeAll(keepingCapacity: true)
        let read = readIndex.load(ordering: .relaxed)
        let write = writeIndex.load(ordering: .acquiring)
        guard write > read else { return }
        let records = records
        for index in read..<write {
            let record = records[index % Self.cycleCapacity]
            batch.cycles.append(StagedCycle(hostTime: record.hostTime, frameCount: record.frameCount))
        }
        let first = records[read % Self.cycleCapacity].start
        let last = records[(write - 1) % Self.cycleCapacity]
        let count = last.start + last.frameCount - first
        let position = first % capacity
        let head = min(count, capacity - position)
        batch.samples.append(contentsOf: UnsafeBufferPointer(start: samples + position, count: head))
        if head < count {
            batch.samples.append(contentsOf: UnsafeBufferPointer(start: samples, count: count - head))
        }
        readIndex.store(write, ordering: .releasing)
    }

    /// Zeroes the storage and resets the indexes and the overrun count.
    /// Call only while neither the realtime block nor the drain is using the ring.
    func reset() {
        samples.update(repeating: 0, count: capacity)
        records.update(repeating: Record(hostTime: 0, frameCount: 0, start: 0), count: Self.cycleCapacity)
        writeIndex.store(0, ordering: .releasing)
        readIndex.store(0, ordering: .releasing)
        overrunCount.store(0, ordering: .relaxed)
    }

    /// A copy of the raw storage, for tests that check zeroing.
    func storageSnapshot() -> [Float] {
        Array(UnsafeBufferPointer(start: samples, count: capacity))
    }

    private static func holds(_ buffer: AudioBuffer, frameCount: Int) -> Bool {
        buffer.mData != nil && buffer.mNumberChannels > 0
            && Int(buffer.mDataByteSize)
                >= frameCount * Int(buffer.mNumberChannels) * MemoryLayout<Float>.size
    }

    /// Writes the mean of every channel (deinterleaved buffers, or interleaved ones by stride).
    private static func mix(
        _ list: UnsafeMutableAudioBufferListPointer, _ range: Range<Int>, frameCount: Int, channelCount: Int,
        from offset: Int, count: Int, into destination: UnsafeMutablePointer<Float>
    ) {
        let scale = 1 / Float(channelCount)
        var first = true
        for index in range {
            let buffer = list[index]
            guard holds(buffer, frameCount: frameCount), let data = buffer.mData else { continue }
            let stride = Int(buffer.mNumberChannels)
            let base = data.assumingMemoryBound(to: Float.self) + offset * stride
            for channel in 0..<stride {
                let source = base + channel
                if first {
                    for index in 0..<count { destination[index] = source[index * stride] * scale }
                    first = false
                } else {
                    for index in 0..<count { destination[index] += source[index * stride] * scale }
                }
            }
        }
    }
}
