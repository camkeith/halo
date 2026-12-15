import AVFoundation
import HaloCore
import HaloData

/// The one owner of a recording's decrypted samples while its detail is shown (add-transcript-player D9). The samples
/// live in HaloData's zeroable `DecryptedSamples`; playback buffers are made with `bufferListNoCopy` over that same
/// memory, so there is no second copy, and readers borrow slices (`withSamples`) instead of getting arrays. `unload()`
/// zeroes the memory; the storage is freed when the last PCM buffer over it goes. Nothing is written to disk.
nonisolated final class DecryptedAudio: Sendable {
    let samples: DecryptedSamples

    init(samples: DecryptedSamples) {
        self.samples = samples
    }

    /// Fixtures and tests.
    convenience init(copying array: [Float]) {
        self.init(samples: DecryptedSamples(copying: array))
    }

    var frameCount: Int { samples.count }
    var duration: Double { Double(samples.count) / Double(SpeechAudioFormat.sampleRate) }
    var isUnloaded: Bool { samples.isUnloaded }

    static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechAudioFormat.sampleRate), channels: 1,
        interleaved: false)

    /// A PCM buffer over frames `start...` of the samples, without copying them; nil after `unload()` or past the end.
    /// The buffer keeps the storage alive until it is freed, so a player node never reads freed memory.
    func buffer(from start: Int) -> AVAudioPCMBuffer? {
        guard !samples.isUnloaded, let format = Self.format, let base = samples.baseAddress, start >= 0,
            start < samples.count
        else { return nil }
        let count = samples.count - start
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        list[0] = AudioBuffer(
            mNumberChannels: 1, mDataByteSize: UInt32(count * MemoryLayout<Float>.size),
            mData: UnsafeMutableRawPointer(base + start))
        let owner = samples
        return AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) { _ in
            withExtendedLifetime(owner) {}
            free(list.unsafeMutablePointer)
        }
    }

    /// Lends `range` of the samples; nil after `unload()`.
    func withSamples<T>(in range: Range<Int>, _ body: (UnsafeBufferPointer<Float>) throws -> T) rethrows -> T? {
        try samples.withSamples(in: range, body)
    }

    /// Zeroes the samples and refuses every later lend. Idempotent.
    func unload() {
        samples.zero()
    }

    /// The envelope, computed by lending 10 s at a time, so a lend holds the lock for about a millisecond.
    func envelope() -> WaveformEnvelope {
        var envelope = WaveformEnvelope()
        let chunk = SpeechAudioFormat.sampleRate * 10
        var start = 0
        while start < samples.count {
            let end = min(start + chunk, samples.count)
            guard samples.withSamples(in: start..<end, { envelope.append($0) }) != nil else { break }
            start = end
        }
        envelope.finish()
        return envelope
    }
}
