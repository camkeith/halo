import CryptoKit
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloData

/// The transcript player's zeroable sample buffer (add-transcript-player D9).
@Suite struct DecryptedSamplesTests {
    @Test func theBufferEqualsReadSamples() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let dictation = try await store.insertDictation(
            rawText: "audio", cleanedText: nil, bundleID: nil, createdAt: Date())
        let samples = (0..<(SpeechAudioFormat.sampleRate * 2 + 321)).map { Float($0 % 97) / 97 - 0.5 }
        let id = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: samples, createdAt: Date())
        let buffer = try await store.readSampleBuffer(recordingID: id)
        #expect(buffer.count == samples.count)
        #expect(buffer.withSamples(in: 0..<buffer.count) { Array($0) } == samples)
        #expect(buffer.withSamples(in: 16_000..<16_010) { Array($0) } == Array(samples[16_000..<16_010]))
        // Out-of-range lends are clamped.
        #expect(buffer.withSamples(in: (samples.count - 2)..<(samples.count + 50)) { $0.count } == 2)
        #expect(try await store.readSamples(recordingID: id) == samples)
    }

    @Test func zeroClearsTheStorageAndRefusesLends() {
        let buffer = DecryptedSamples(copying: [0.5, -0.25, 1])
        buffer.zero()
        #expect(buffer.storageSnapshot() == [0, 0, 0])
        #expect(buffer.withSamples(in: 0..<3) { Array($0) } == nil)
        #expect(buffer.isUnloaded)
        buffer.zero()
        #expect(buffer.storageSnapshot() == [0, 0, 0])
    }

    @Test func eachFramesPlaintextIsZeroedAfterItsFrame() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let dictation = try await store.insertDictation(
            rawText: "audio", cleanedText: nil, bundleID: nil, createdAt: Date())
        let samples = (0..<(SpeechAudioFormat.sampleRate * 3)).map { _ in Float(0.75) }
        let id = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: samples, createdAt: Date())
        let seen = Mutex<[Bool]>([])
        let allocations = Mutex<[Int]>([])
        let observeScratch: @Sendable (Data) -> Void = { plain in
            seen.withLock { $0.append(plain.allSatisfy { $0 == 0 }) }
        }
        let observeAllocation: @Sendable (Int) -> Void = { count in allocations.withLock { $0.append(count) } }
        _ = try await AudioFile.$scratchObserver.withValue(observeScratch) {
            try await DecryptedSamples.$allocationObserver.withValue(observeAllocation) {
                try await store.readSampleBuffer(recordingID: id)
            }
        }
        #expect(seen.withLock { $0 } == [true, true, true])
        #expect(allocations.withLock { $0 } == [samples.count])
    }
}
