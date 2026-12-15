import Foundation
import os

/// A recording's decrypted samples in one buffer that can be zeroed (add-transcript-player D9). A `[Float]` cannot be
/// zeroed reliably (copy on write shares it with every task that holds it, and growth frees old storage unzeroed), so
/// the transcript player holds its audio here: one allocation at the recording's total sample count, decrypted frame
/// by frame straight into its slice, lent to readers as an `UnsafeBufferPointer` and never returned as an array.
/// `zero()` clears it once and for all; `deinit` zeroes and deallocates.
public final class DecryptedSamples: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private let storage: UnsafeMutableBufferPointer<Float>
    private var unloaded = false

    /// Called once per allocation (tests only), to prove the buffer is allocated once.
    @TaskLocal static var allocationObserver: (@Sendable (Int) -> Void)?

    /// A zero-filled buffer of `count` samples.
    init(count: Int) {
        storage = UnsafeMutableBufferPointer<Float>.allocate(capacity: max(count, 0))
        storage.initialize(repeating: 0)
        Self.allocationObserver?(count)
    }

    /// Samples from an array (fixtures and tests).
    public convenience init(copying samples: [Float]) {
        self.init(count: samples.count)
        _ = storage.update(fromContentsOf: samples)
    }

    deinit {
        storage.update(repeating: 0)
        storage.deallocate()
    }

    /// The number of samples.
    public var count: Int { storage.count }

    /// Whether `zero()` has run.
    public var isUnloaded: Bool { lock.withLock { unloaded } }

    /// Lends `range` (clamped to the buffer) to `body` under the lock; nil after `zero()`. Keep `body` short (a lend of
    /// 10 s holds the lock for about a millisecond) and never let the pointer escape it.
    public func withSamples<T>(in range: Range<Int>, _ body: (UnsafeBufferPointer<Float>) throws -> T) rethrows -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard !unloaded else { return nil }
        let lower = min(max(range.lowerBound, 0), storage.count)
        let upper = min(max(range.upperBound, lower), storage.count)
        return try body(UnsafeBufferPointer(rebasing: storage[lower..<upper]))
    }

    /// Lends the whole buffer as mutable memory so a PCM buffer can share it without a copy (the app's
    /// `DecryptedAudio`). The caller must not use the pointer after `zero()`.
    public var baseAddress: UnsafeMutablePointer<Float>? { storage.baseAddress }

    /// Zeroes the samples and refuses every later lend. Idempotent.
    public func zero() {
        lock.withLock {
            storage.update(repeating: 0)
            unloaded = true
        }
    }

    /// Writes `frame` (little-endian Float32 bytes, or a meeting track's 16-bit PCM, add-meeting-capture D6) at sample
    /// `offset`. Used only while decrypting.
    func write(frame: Data, format: AudioFile.SampleFormat = .float32, at offset: Int) throws {
        let width = format.bytesPerSample
        let count = frame.count / width
        guard frame.count.isMultiple(of: width), offset >= 0, offset + count <= storage.count else {
            throw StoreError.invalidAudio
        }
        frame.withUnsafeBytes { raw in
            for index in 0..<count {
                switch format {
                case .float32:
                    storage[offset + index] = Float(
                        bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)))
                case .int16:
                    storage[offset + index] =
                        Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
                        / 32_767
                }
            }
        }
    }

    /// A copy of the storage's bytes for tests that check zeroing.
    func storageSnapshot() -> [Float] { Array(storage) }
}
