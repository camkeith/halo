import Foundation
import HaloCore
import Synchronization
import Testing

@testable import Halo

/// The word timing pass shares Retry's queue (add-transcript-player D4, D6, D9).
extension DictationRetryTests {
    @Test func aRetryWaitsForARunningTimingPass() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let speech = FakeSpeech(gate: gate)
        let retry = Self.retry(speech)
        let audio = DecryptedAudio(copying: historySamples(16_000))
        let timing = Task { await retry.wordTimes(audio: audio, language: .en) }
        while speech.state.withLock({ $0.events }) != ["begin", "finishing"] { await Task.yield() }
        let again = Task { await retry.transcribe(samples: historySamples(16_000), language: .en, engine: nil) }
        for _ in 0..<200 { await Task.yield() }
        #expect(speech.state.withLock { $0.events } == ["begin", "finishing"])
        open.yield()
        _ = await timing.value
        _ = await again.value
        let state = speech.state.withLock { $0 }
        #expect(state.events == ["begin", "finishing", "finished", "begin", "finishing", "finished"])
        #expect(state.requests.map(\.wordTimes) == [true, false])
        // The service picks the timing engine (D4).
        #expect(state.requests.first?.preferredEngine == nil)
        #expect(state.requests.allSatisfy { $0.kind == .history })
    }

    @Test func aQueuedPassForAHiddenDictationNeverBeginsASession() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let speech = FakeSpeech(gate: gate)
        let retry = Self.retry(speech)
        let running = Task { await retry.transcribe(samples: historySamples(16_000), language: .en, engine: nil) }
        while speech.state.withLock({ $0.events }) != ["begin", "finishing"] { await Task.yield() }
        let audio = DecryptedAudio(copying: historySamples(16_000))
        let queued = Task { await retry.wordTimes(audio: audio, language: .en) }
        for _ in 0..<50 { await Task.yield() }
        // The dictation is no longer shown.
        queued.cancel()
        open.yield()
        _ = await running.value
        #expect(await queued.value == nil)
        let requests = speech.state.withLock { $0.requests }
        #expect(requests.count == 1)
        #expect(requests.first?.wordTimes == false)
    }

    @Test func cancellingARunningPassCancelsItsSession() async {
        let (gate, _) = AsyncStream<Void>.makeStream()
        let speech = FakeSpeech(gate: gate)
        let retry = Self.retry(speech)
        let audio = DecryptedAudio(copying: historySamples(16_000))
        let timing = Task { await retry.wordTimes(audio: audio, language: .en) }
        while speech.state.withLock({ $0.events }) != ["begin", "finishing"] { await Task.yield() }
        timing.cancel()
        _ = await timing.value
        for _ in 0..<1_000 where !speech.state.withLock({ $0.events.contains("cancel") }) {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(speech.state.withLock { $0.events.contains("cancel") })
    }

    @Test func everySentWindowIsZeroedAfterSending() async {
        let speech = FakeSpeech()
        let retry = Self.retry(speech)
        let windows = Mutex<[(count: Int, zero: Bool)]>([])
        await retry.observeSentWindows { window in
            let zero = window.allSatisfy { $0 == 0 }
            windows.withLock { $0.append((window.count, zero)) }
        }
        let audio = DecryptedAudio(copying: historySamples(40_000, offset: 1))
        _ = await retry.wordTimes(audio: audio, language: .en)
        let sent = windows.withLock { $0 }
        let counts = sent.map { $0.count }
        let zeroed = sent.allSatisfy { $0.zero }
        #expect(counts == [16_000, 16_000, 8_000])
        #expect(zeroed)
        #expect(speech.state.withLock { $0.chunks } == [16_000, 16_000, 8_000])
        // The recording itself is untouched: the player still plays it.
        let kept = audio.withSamples(in: 0..<40_000) { samples in samples.contains { $0 != 0 } }
        #expect(kept == true)
    }
}
