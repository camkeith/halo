@preconcurrency import CoreML
import FluidAudio
import Foundation
import HaloCore

/// One meeting session's voice detector (add-meeting-capture D10): one detector stream and a remainder buffer, so
/// flags always come from contiguous 4,096-sample (256 ms) windows of the session timeline, whatever the append size.
/// The flags are a gate only: they never cut ASR segments on a clean track.
public actor VoiceGate {
    /// Silero's window, `VadManager.chunkSize`.
    static let windowSamples = 4_096

    /// One completed window, its first sample on the session timeline and its flag (nil when not classified).
    struct Window: Sendable {
        var samples: [Float]
        var start: Int
        var speech: Bool?
    }

    private let stream: any VoiceActivityStream
    private var remainder: [Float] = []
    private var position = 0

    init(stream: any VoiceActivityStream) {
        self.stream = stream
    }

    /// Returns every window `samples` completes, in order; the rest waits for the next append. Only windows for which
    /// `classify` returns true (given the window's first sample) reach the detector.
    func append(_ samples: [Float], classify: @Sendable (Int) -> Bool = { _ in true }) async throws -> [Window] {
        remainder += samples
        var windows: [Window] = []
        var offset = 0
        while remainder.count - offset >= Self.windowSamples {
            let window = Array(remainder[offset..<offset + Self.windowSamples])
            let speech = classify(position) ? try await stream.isSpeech(window) : nil
            windows.append(Window(samples: window, start: position, speech: speech))
            offset += Self.windowSamples
            position += Self.windowSamples
        }
        remainder.removeFirst(offset)
        return windows
    }

    /// The incomplete last window, unclassified, and its first sample; empties the buffer.
    func drain() -> Window {
        defer {
            position += remainder.count
            remainder = []
        }
        return Window(samples: remainder, start: position, speech: nil)
    }

    /// At finish, pad only the detector input. Classify against the actual audio range and return its original length.
    func drain(classify: @Sendable (Range<Int>) -> Bool) async throws -> Window {
        guard !remainder.isEmpty, classify(position..<position + remainder.count) else { return drain() }
        let padding = [Float](repeating: 0, count: Self.windowSamples - remainder.count)
        let speech = try await stream.isSpeech(remainder + padding)
        var tail = drain()
        tail.speech = speech
        return tail
    }
}

extension VoiceGate {
    /// The compiled model inside the pinned Silero install directory.
    static let modelName = "silero-vad-unified-256ms-v6.2.1.mlmodelc"

    /// Loads Silero from an install directory the caller has verified, CPU only (synthesis D32): the model through
    /// `MLModel(contentsOf:configuration:)`, then `VadManager(config:vadModel:)`, a loader that never fetches anything.
    public static let liveLoader: VoiceActivityLoader = { directory in
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: directory.appending(path: modelName), configuration: configuration)
        return SileroDetector(manager: VadManager(config: VadConfig(computeUnits: .cpuOnly), vadModel: model))
    }
}

/// Silero VAD shared by every session; each stream keeps its own state.
final class SileroDetector: VoiceActivityDetector {
    private let manager: VadManager

    init(manager: VadManager) {
        self.manager = manager
    }

    func makeStream() async -> any VoiceActivityStream {
        SileroStream(manager: manager, state: await manager.makeStreamState())
    }
}

/// One session's Silero stream state; a window is speech while the stream's hysteresis is triggered.
actor SileroStream: VoiceActivityStream {
    private let manager: VadManager
    private var state: VadStreamState

    init(manager: VadManager, state: VadStreamState) {
        self.manager = manager
        self.state = state
    }

    func isSpeech(_ window: [Float]) async throws -> Bool {
        let result = try await manager.processStreamingChunk(window, state: state)
        state = result.state
        return result.state.triggered
    }
}
