import Darwin
import Testing

@testable import HaloPlatform

/// The synthetic Others source and the fake process list that later meeting tests drive (add-meeting-capture D22).
@Suite struct SyntheticSystemAudioTests {
    /// Collects up to `count` chunks from `source`.
    private func collect(_ recording: SystemAudioRecording, count: Int) async -> [TimedChunk] {
        var chunks: [TimedChunk] = []
        for await chunk in recording.chunks {
            chunks.append(chunk)
            if chunks.count == count { break }
        }
        return chunks
    }

    @Test func steppedDeliveryHasIncreasingHostTimes() async throws {
        let source = SyntheticSystemAudio(startHostTime: 1_000)
        let recording = try source.start()
        #expect(source.step(10) == 10)
        let chunks = await collect(recording, count: 10)
        #expect(chunks.count == 10)
        #expect(chunks.first?.hostTime == 1_000)
        for (previous, next) in zip(chunks, chunks.dropFirst()) {
            #expect(next.hostTime > previous.hostTime)
            #expect(abs(milliseconds(from: previous.hostTime, to: next.hostTime) - 100) < 0.01)
        }
        #expect(chunks.allSatisfy { $0.samples.count == 1_600 && !$0.discontinuity })
        #expect(chunks[0].samples.contains { $0 != 0 })
    }

    @Test func nothingIsDeliveredBeforeStartOrWhileStalledButTimePasses() async throws {
        let source = SyntheticSystemAudio(startHostTime: 1_000)
        #expect(source.step(2) == 0)
        let recording = try source.start()
        source.stall()
        #expect(source.step(4) == 0)
        source.resume(rebuilt: .stalled)
        #expect(source.step() == 1)
        let chunk = try #require(await collect(recording, count: 1).first)
        #expect(chunk.discontinuity)
        #expect(chunk.hostTime == source.hostTime(atSample: 6 * 1_600))
        var events = recording.events.makeAsyncIterator()
        #expect(await events.next() == .rebuilt(.stalled))
    }

    @Test func zerosModeDeliversExactZeros() async throws {
        let source = SyntheticSystemAudio()
        let recording = try source.start()
        #expect(source.deliverZeros(seconds: 1) == 10)
        source.step()
        let chunks = await collect(recording, count: 11)
        #expect(chunks.prefix(10).allSatisfy { $0.samples.allSatisfy { $0 == 0 } })
        #expect(chunks[10].samples.contains { $0 != 0 })
    }

    @Test func aFormatChangeMarksTheNextChunk() async throws {
        let source = SyntheticSystemAudio()
        let recording = try source.start()
        source.step()
        source.changeFormat()
        source.step(2)
        let chunks = await collect(recording, count: 3)
        #expect(chunks.map(\.discontinuity) == [false, true, false])
        var events = recording.events.makeAsyncIterator()
        #expect(await events.next() == .rebuilt(.format))
    }

    @Test func pacedModeDeliversInRealTime() async throws {
        let source = SyntheticSystemAudio(chunkSize: 160, paced: true)
        let recording = try source.start()
        let chunks = await collect(recording, count: 5)
        source.stop()
        #expect(chunks.count == 5)
        #expect(source.stops == 1)
    }

    @Test(.timeLimit(.minutes(1))) func stoppedRecordingFinishesBothStreamsAcrossRestart() async throws {
        let source = SyntheticSystemAudio(startHostTime: 1_000)
        let retired = try source.start()
        #expect(source.step() == 1)
        source.post(.rebuilt(.format))
        source.stop()

        let active = try source.start()
        #expect(source.step() == 1)
        source.post(.unavailable)

        var retiredChunks = retired.chunks.makeAsyncIterator()
        var retiredEvents = retired.events.makeAsyncIterator()
        #expect(await retiredChunks.next()?.hostTime == source.hostTime(atSample: 0))
        #expect(await retiredChunks.next() == nil)
        #expect(await retiredEvents.next() == .rebuilt(.format))
        #expect(await retiredEvents.next() == nil)

        var activeChunks = active.chunks.makeAsyncIterator()
        var activeEvents = active.events.makeAsyncIterator()
        #expect(await activeChunks.next()?.hostTime == source.hostTime(atSample: 1_600))
        #expect(await activeChunks.next() == nil)
        #expect(await activeEvents.next() == .unavailable)
        #expect(await activeEvents.next() == nil)
    }

    @Test func theFakeProcessListReportsOutputFromOtherProcesses() {
        let list = FakeProcessList()
        #expect(!list.othersRunOutput)
        list.set([FakeProcessList.process("us.zoom.xos", input: true)])
        #expect(!list.othersRunOutput)
        list.set([FakeProcessList.process("us.zoom.xos", input: true, output: true)])
        #expect(list.othersRunOutput)
    }
}
