import AVFoundation
import HaloCore
import os

/// Why the self-test's spoken sample could not be made; the raw values are the codes logged (add-model-self-test D12).
public enum SelfTestSampleError: String, Error, Sendable, Equatable {
    /// The Mac has no English voice.
    case noVoice
    /// The synthesizer delivered no audio.
    case empty
    /// The stream did not end within the ceiling.
    case timedOut
}

/// The speech self-test's audio (add-model-self-test D3): the Mac's own voice speaks the fixed sentence into memory
/// through `AVSpeechSynthesizer.write(_:toBufferCallback:)`. Nothing is shipped, recorded to disk or cached; the
/// samples live for one check.
public enum SelfTestSpeechSample {
    /// The synthesizer seam; tests pass fakes.
    public struct Synthesize: Sendable {
        /// Receives one buffer, on any thread; a zero-length buffer ends the stream.
        public typealias Deliver = @Sendable (AVAudioBuffer) -> Void

        /// Starts speaking `text` and hands each buffer to `deliver`, on any thread; a zero-length buffer ends the
        /// stream. Returns the object to keep alive until the stream ends.
        public var start: @MainActor @Sendable (_ text: String, _ deliver: @escaping Deliver) throws -> AnyObject

        public init(
            start: @escaping @MainActor @Sendable (_ text: String, _ deliver: @escaping Deliver) throws -> AnyObject
        ) {
            self.start = start
        }

        /// The system synthesizer with the en-US voice, else the first English voice, at the default rate and pitch.
        public static let system = Synthesize { text, deliver in
            let voice =
                AVSpeechSynthesisVoice(language: "en-US")
                ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix("en") }
            guard let voice else { throw SelfTestSampleError.noVoice }
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = voice
            let synthesizer = AVSpeechSynthesizer()
            synthesizer.write(utterance, toBufferCallback: deliver)
            return synthesizer
        }
    }

    /// Silence padded at each end so the engine's framing never clips the first or last word.
    public static let padding = Duration.milliseconds(300)

    /// Speaks `text` and returns it as 16 kHz mono Float32 with `padding` of silence at both ends. Throws
    /// `SelfTestSampleError`, or the error `synthesize` throws.
    @MainActor
    public static func make(
        text: String = ModelSelfTestSample.sentence, synthesize: Synthesize = .system,
        ceiling: Duration = .seconds(10)
    ) async throws -> [Float] {
        let stream = Stream()
        var keeper: AnyObject?
        let timeout = Task {
            do {
                try await Task.sleep(for: ceiling)
                stream.finish(.failure(SelfTestSampleError.timedOut))
            } catch {}
        }
        defer { timeout.cancel() }
        let output = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Stream.Output, any Error>) in
            stream.attach(continuation)
            do {
                keeper = try synthesize.start(text, { @Sendable buffer in stream.receive(buffer) })
            } catch {
                stream.finish(.failure(error))
            }
        }
        withExtendedLifetime(keeper) {}
        let (samples, sampleRate) = output
        guard !samples.isEmpty, sampleRate > 0,
            let buffer = MicrophoneCapture.makeBuffer(channels: [samples], sampleRate: sampleRate),
            let converter = MicrophoneCapture.makeConverter(from: buffer.format)
        else { throw SelfTestSampleError.empty }
        let converted = MicrophoneCapture.convert(buffer, using: converter) + MicrophoneCapture.flush(converter)
        guard !converted.isEmpty else { throw SelfTestSampleError.empty }
        let pad = [Float](repeating: 0, count: Int(Double(SpeechAudioFormat.sampleRate) * (padding / .seconds(1))))
        return pad + converted + pad
    }

    /// The accumulator the buffer callback writes into from any thread; it resumes the continuation exactly once.
    private final class Stream: Sendable {
        typealias Output = (samples: [Float], sampleRate: Double)

        private struct State {
            var samples: [Float] = []
            var sampleRate: Double = 0
            /// Taken by the first `finish`, so a later end-of-stream buffer or the ceiling resumes nothing.
            var continuation: CheckedContinuation<Output, any Error>?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func attach(_ continuation: CheckedContinuation<Output, any Error>) {
            state.withLock { $0.continuation = continuation }
        }

        func receive(_ buffer: AVAudioBuffer) {
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            guard pcm.frameLength > 0 else { return finish(.success(())) }
            let samples = Self.firstChannel(pcm)
            let sampleRate = pcm.format.sampleRate
            state.withLock { state in
                guard state.continuation != nil else { return }
                state.samples += samples
                state.sampleRate = sampleRate
            }
        }

        func finish(_ result: Result<Void, any Error>) {
            let resumed = state.withLock { state -> (CheckedContinuation<Output, any Error>, Output)? in
                guard let continuation = state.continuation else { return nil }
                state.continuation = nil
                defer { state.samples = [] }
                return (continuation, (state.samples, state.sampleRate))
            }
            guard let (continuation, output) = resumed else { return }
            switch result {
            case .success: continuation.resume(returning: output)
            case .failure(let error): continuation.resume(throwing: error)
            }
        }

        /// The first channel as Float32; the system voices are mono Float32, Int16 is scaled to match.
        private static func firstChannel(_ pcm: AVAudioPCMBuffer) -> [Float] {
            let frames = Int(pcm.frameLength)
            let stride = pcm.stride
            if let data = pcm.floatChannelData {
                return (0..<frames).map { data[0][$0 * stride] }
            }
            if let data = pcm.int16ChannelData {
                return (0..<frames).map { Float(data[0][$0 * stride]) / 32_768 }
            }
            return []
        }
    }
}
