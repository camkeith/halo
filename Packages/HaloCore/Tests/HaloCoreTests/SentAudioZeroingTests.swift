import Foundation
import Synchronization
import Testing

@testable import HaloCore

/// Audio bytes sent to a service are zeroed when the last copy is freed (add-transcript-player D9). A window is
/// 16,000 samples; `Data` keeps buffers that large out of line, so the bytes live until the last copy goes.
@Suite struct SentAudioZeroingTests {
    @Test func theBytesAreZeroedBeforeTheyAreFreed() throws {
        let samples = (0..<1_600).map { Float($0 % 200 - 100) / 100 }
        let seen = Mutex<[UInt8]?>(nil)
        do {
            let data = SpeechAudioFormat.data(from: samples) { bytes in seen.withLock { $0 = Array(bytes) } }
            let decoded = try SpeechAudioFormat.samples(from: data)
            #expect(decoded == samples)
            withExtendedLifetime(data) { #expect(seen.withLock { $0 } == nil) }
        }
        let bytes = try #require(seen.withLock { $0 })
        #expect(bytes.count == 6_400)
        #expect(bytes.allSatisfy { $0 == 0 })
    }

    @Test func noSamplesIsEmptyData() {
        #expect(SpeechAudioFormat.data(from: []).isEmpty)
    }
}
