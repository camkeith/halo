import Darwin

/// The hub's last 30 s of converted 16 kHz mono audio, in memory only (add-capture-hub D5).
///
/// Samples carry a monotonic index that `clear()` resets to 0. Each IO cycle adds one anchor whose
/// index the hub computes from the cumulative input frame count, so an anchor can point a few
/// samples past `endIndex` until the converter catches up. Used by the drain under the hub's lock.
struct CaptureHistory {
    struct Anchor: Equatable, Sendable {
        var sampleIndex: Int
        var hostTime: UInt64
        var sampleRate: Double
    }

    static let sampleRate = 16_000.0

    let capacity: Int
    let anchorCapacity: Int
    private(set) var storage: [Float]
    private var anchors: [Anchor]
    private var anchorHead = 0
    private(set) var anchorCount = 0
    /// Index one past the newest sample.
    private(set) var endIndex = 0

    init(capacity: Int = 480_000, anchorCapacity: Int = 4_096) {
        self.capacity = capacity
        self.anchorCapacity = anchorCapacity
        storage = Array(repeating: 0, count: capacity)
        anchors = Array(repeating: Anchor(sampleIndex: 0, hostTime: 0, sampleRate: 0), count: anchorCapacity)
    }

    /// Index of the oldest sample still held.
    var oldestIndex: Int { max(0, endIndex - capacity) }

    mutating func append(_ samples: [Float], anchors new: [Anchor]) {
        var source = samples[...]
        if source.count > capacity {
            endIndex += source.count - capacity
            source = source.suffix(capacity)
        }
        let position = endIndex % capacity
        let head = min(source.count, capacity - position)
        storage.replaceSubrange(position..<(position + head), with: source.prefix(head))
        storage.replaceSubrange(0..<(source.count - head), with: source.dropFirst(head))
        endIndex += source.count
        for anchor in new {
            anchors[(anchorHead + anchorCount) % anchorCapacity] = anchor
            if anchorCount == anchorCapacity {
                anchorHead = (anchorHead + 1) % anchorCapacity
            } else {
                anchorCount += 1
            }
        }
    }

    /// Index of the sample captured at `hostTime`: the anchor of the cycle that contains the
    /// instant plus the in-cycle offset at 16 kHz, clamped to that cycle (D6). An instant before
    /// the first anchor gives the first anchored sample; with no anchors, the next sample to come.
    /// Never below `oldestIndex`.
    func index(at hostTime: UInt64, timebase: mach_timebase_info_data_t) -> Int {
        guard anchorCount > 0 else { return endIndex }
        var low = 0
        var high = anchorCount
        while low < high {
            let middle = (low + high) / 2
            if anchor(middle).hostTime <= hostTime { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return max(anchor(0).sampleIndex, oldestIndex) }
        let cycle = anchor(low - 1)
        let nanoseconds =
            Double(hostTime - cycle.hostTime) * Double(timebase.numer) / Double(timebase.denom)
        var index = cycle.sampleIndex + Int((nanoseconds / 1e9 * Self.sampleRate).rounded())
        if low < anchorCount { index = min(index, anchor(low).sampleIndex) }
        return max(index, oldestIndex)
    }

    /// The host time at which sample `index` was captured: the newest anchor at or before it plus the
    /// offset at 16 kHz (the inverse of `index(at:timebase:)`); nil with no anchors.
    func hostTime(at index: Int, timebase: mach_timebase_info_data_t) -> UInt64? {
        guard anchorCount > 0 else { return nil }
        var low = 0
        var high = anchorCount
        while low < high {
            let middle = (low + high) / 2
            if anchor(middle).sampleIndex <= index { low = middle + 1 } else { high = middle }
        }
        let cycle = anchor(max(low - 1, 0))
        let nanoseconds = Double(max(0, index - cycle.sampleIndex)) / Self.sampleRate * 1e9
        return cycle.hostTime + UInt64((nanoseconds * Double(timebase.denom) / Double(timebase.numer)).rounded())
    }

    /// The held samples in `start..<end`, clamped to `oldestIndex..<endIndex`.
    func samples(from start: Int, to end: Int) -> [Float] {
        let lower = max(start, oldestIndex)
        let upper = min(end, endIndex)
        guard lower < upper else { return [] }
        let position = lower % capacity
        let count = upper - lower
        let head = min(count, capacity - position)
        return Array(storage[position..<(position + head)]) + storage[0..<(count - head)]
    }

    /// Zeroes every sample and resets the indexes and anchors.
    mutating func clear() {
        storage.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        anchorHead = 0
        anchorCount = 0
        endIndex = 0
    }

    private func anchor(_ logical: Int) -> Anchor {
        anchors[(anchorHead + logical) % anchorCapacity]
    }
}
