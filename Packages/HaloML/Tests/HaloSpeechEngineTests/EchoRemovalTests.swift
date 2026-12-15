import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// Echo removal inside speaker spans with a fake canceller that keeps LocalVQE's timing (add-meeting-capture D10).
@Suite(.timeLimit(.minutes(1))) struct EchoRemovalTests {
    static let second = SpeechAudioFormat.sampleRate

    /// Runs `mic` and `reference` through `removal` in `piece`-sample appends and returns the whole output.
    static func run(_ removal: EchoRemoval, mic: [Float], reference: [Float], piece: Int) async throws -> [Float] {
        var output: [Float] = []
        var start = 0
        while start < mic.count {
            let end = min(start + piece, mic.count)
            output += try await removal.process(
                mic: Array(mic[start..<end]), reference: Array(reference[start..<end]))
            start = end
        }
        return output + (try await removal.finish())
    }

    @Test func onlyTheSpeakerSpanIsProcessed() async throws {
        let echo = FakeEcho()
        let removal = EchoRemoval(
            canceller: echo, speakerRanges: [MeetingTimeRange(startMilliseconds: 2_000, endMilliseconds: 8_000)])
        let mic = (0..<(10 * Self.second)).map { Float($0 % 97) / 100 }
        let reference = (0..<(10 * Self.second)).map { Float($0 % 13) / 1_000 }
        let output = try await Self.run(removal, mic: mic, reference: reference, piece: Self.second)
        #expect(output.count == mic.count)
        let streams = echo.streams.withLock { $0 }
        #expect(streams.count == 1)
        let state = try #require(streams.first).state.withLock { $0 }
        let span = (2 * Self.second)..<(8 * Self.second)
        #expect(state.mic == Array(mic[span]))
        #expect(state.reference == Array(reference[span]))
        #expect(state.flushed)
        // Outside the span the samples are untouched; inside they are mic minus reference.
        #expect(Array(output[..<span.lowerBound]) == Array(mic[..<span.lowerBound]))
        #expect(Array(output[span.upperBound...]) == Array(mic[span.upperBound...]))
        #expect(Array(output[span]) == span.map { mic[$0] - reference[$0] })
    }

    @Test func alignmentAcrossABlockBoundary() async throws {
        let echo = FakeEcho()
        let removal = EchoRemoval(
            canceller: echo, speakerRanges: [MeetingTimeRange(startMilliseconds: 25_000, endMilliseconds: 35_000)])
        let count = 40 * Self.second
        let impulse = 30 * Self.second + 100
        var mic = [Float](repeating: 0, count: count)
        mic[impulse] = 1
        let reference = [Float](repeating: 0, count: count)
        // 30 s pieces: the span crosses the boundary between the first and second piece.
        let output = try await Self.run(removal, mic: mic, reference: reference, piece: 30 * Self.second)
        #expect(output.count == count)
        #expect(output.firstIndex(of: 1) == impulse)
        #expect(output.filter { $0 != 0 }.count == 1)
        #expect(echo.streams.withLock { $0.count } == 1)
    }

    @Test func twoSpansOpenTwoStreams() async throws {
        let echo = FakeEcho()
        let removal = EchoRemoval(
            canceller: echo,
            speakerRanges: [
                MeetingTimeRange(startMilliseconds: 5_000, endMilliseconds: 6_000),
                MeetingTimeRange(startMilliseconds: 1_000, endMilliseconds: 2_000),
            ])
        let mic = [Float](repeating: 0.5, count: 8 * Self.second)
        let output = try await Self.run(
            removal, mic: mic, reference: [Float](repeating: 0.25, count: mic.count), piece: 700)
        #expect(output.count == mic.count)
        let streams = echo.streams.withLock { $0 }
        #expect(streams.map { $0.state.withLock { $0.mic.count } } == [Self.second, Self.second])
        #expect(output.filter { $0 == 0.25 }.count == 2 * Self.second)
    }

    @Test func notInstalledPassesRawAudioAndReportsIt() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let runner = FakeRunner()
        let engine = try await MeetingSessionTests.engine(store: store, runner: runner)
        let request = SpeechSessionRequest(
            sessionID: UUID(), language: .en, kind: .meetingRepass, track: .me, echoReference: true,
            speakerRanges: [MeetingTimeRange(startMilliseconds: 0, endMilliseconds: 4_000)])
        guard case .success((_, let session)) = await engine.beginMeetingSession(request) else {
            Issue.record("the repass did not open")
            return
        }
        let mic = [Float](repeating: 0.5, count: 5 * Self.second)
        _ = await session.append(mic)
        await session.appendReference([Float](repeating: 0.25, count: mic.count))
        guard case .transcribed(let transcript) = await session.finish() else {
            Issue.record("the repass failed")
            return
        }
        #expect(transcript.echoNotRemoved)
        #expect(runner.calls.withLock { $0.wordInputs } == [mic])
    }

    @Test func installedRemovesEchoBeforeTheDecoder() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(store.echoSpec)
        let runner = FakeRunner()
        let fake = FakeEcho()
        let echo = MeetingModelLoader<any EchoCanceller>(fake)
        let engine = try await MeetingSessionTests.engine(store: store, runner: runner, echo: echo)
        let request = SpeechSessionRequest(
            sessionID: UUID(), language: .en, kind: .meetingRepass, track: .me, echoReference: true,
            speakerRanges: [MeetingTimeRange(startMilliseconds: 1_000, endMilliseconds: 3_000)])
        guard case .success((_, let session)) = await engine.beginMeetingSession(request) else {
            Issue.record("the repass did not open")
            return
        }
        for _ in 0..<5 {
            _ = await session.append([Float](repeating: 0.5, count: Self.second))
            await session.appendReference([Float](repeating: 0.25, count: Self.second))
        }
        guard case .transcribed(let transcript) = await session.finish() else {
            Issue.record("the repass failed")
            return
        }
        #expect(!transcript.echoNotRemoved)
        let decoded = try #require(runner.calls.withLock { $0.wordInputs.first })
        #expect(decoded.count == 5 * Self.second)
        #expect(decoded.filter { $0 == 0.25 }.count == 2 * Self.second)
        #expect(Array(decoded[..<Self.second]).allSatisfy { $0 == 0.5 })
        #expect(echo.directories.withLock { $0.count } == 1)
    }
}
