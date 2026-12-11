@preconcurrency import CoreML
import FluidAudio
import Foundation
import HaloCore

/// Echo removal for the Me track in the post pass (add-meeting-capture D10): inside each speaker span, the Me samples
/// go through one canceller stream with the Others samples of the same instants as the far-end reference; outside
/// the spans they pass through untouched. Input arrives in order, in any piece size; the output is the same samples
/// in order, sample-aligned with the input (the canceller's own output is already aligned, so no delay compensation is
/// added), and its total length equals the input's after `finish()`. A stream is flushed at its span's end, so state
/// carries across blocks and memory stays bounded however long the span is.
public actor EchoRemoval {
    private let canceller: any EchoCanceller
    /// Speaker spans in samples on the track timeline, sorted.
    private let spans: [Range<Int>]
    private var position = 0
    private var stream: (any EchoStream)?

    init(canceller: any EchoCanceller, speakerRanges: [MeetingTimeRange]) {
        self.canceller = canceller
        let perMillisecond = SpeechAudioFormat.sampleRate / 1_000
        let ranges = speakerRanges.map {
            $0.startMilliseconds * perMillisecond..<$0.endMilliseconds * perMillisecond
        }
        spans = ranges.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// Processes `mic` with the equally long `reference` and returns every output sample that is ready.
    func process(mic: [Float], reference: [Float]) async throws -> [Float] {
        var output: [Float] = []
        var offset = 0
        while offset < mic.count {
            let at = position + offset
            if let span = spans.first(where: { $0.contains(at) }) {
                let end = offset + min(mic.count - offset, span.upperBound - at)
                let active: any EchoStream
                if let stream {
                    active = stream
                } else {
                    active = try await canceller.makeStream()
                    stream = active
                }
                output += try await active.enhance(
                    mic: Array(mic[offset..<end]), reference: Array(reference[offset..<end]))
                offset = end
                if position + offset == span.upperBound { output += try await closeStream() }
            } else {
                output += try await closeStream()
                let next = spans.first { $0.lowerBound > at }?.lowerBound ?? Int.max
                let end = offset + min(mic.count - offset, next - at)
                output += mic[offset..<end]
                offset = end
            }
        }
        position += mic.count
        return output
    }

    /// Flushes an open span at the end of the track.
    func finish() async throws -> [Float] {
        try await closeStream()
    }

    private func closeStream() async throws -> [Float] {
        guard let stream else { return [] }
        self.stream = nil
        return try await stream.flush()
    }
}

extension EchoRemoval {
    /// Loads LocalVQE v1.3 (256 ms calls, CPU only) from an install directory the caller has verified, with the
    /// library's local loader.
    public static let liveLoader: EchoCancellerLoader = { directory in
        LocalVqeCanceller(
            manager: try LocalVqeManager(
                config: LocalVqeConfig(variant: .v13, chunk: .batch256ms, computeUnits: .cpuOnly),
                modelDirectory: directory))
    }
}

/// LocalVQE behind the `EchoCanceller` seam.
final class LocalVqeCanceller: EchoCanceller {
    private let manager: LocalVqeManager

    init(manager: LocalVqeManager) {
        self.manager = manager
    }

    func makeStream() async throws -> any EchoStream {
        LocalVqeEchoStream(stream: try await manager.makeStream())
    }
}

final class LocalVqeEchoStream: EchoStream {
    private let stream: LocalVqeStream

    init(stream: LocalVqeStream) {
        self.stream = stream
    }

    func enhance(mic: [Float], reference: [Float]) async throws -> [Float] {
        try await stream.enhance(mic: mic, reference: reference)
    }

    func flush() async throws -> [Float] {
        try await stream.flush()
    }
}
