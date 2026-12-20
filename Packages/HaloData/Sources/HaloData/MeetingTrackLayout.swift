import HaloCore

/// Places one track's finished recordings on the meeting timeline. Earlier recordings own overlaps, and gaps
/// remain silence. Both the transcript pass and playback use the same placement.
public struct MeetingTrackLayout: Sendable {
    private struct Piece: Sendable {
        let recordingID: String
        let timeline: Range<Int>
        let recordingStart: Int
    }

    public struct Slice: Sendable {
        public let recordingID: String
        public let timeline: Range<Int>
        public let recording: Range<Int>
    }

    private let pieces: [Piece]
    public var sampleCount: Int { pieces.last?.timeline.upperBound ?? 0 }

    public init(recordings: [MeetingRecordingInfo], finalFrameSamples: [String: Int]) throws {
        var pieces: [Piece] = []
        let sampleRate = SpeechAudioFormat.sampleRate
        for recording in recordings.sorted(by: {
            ($0.startOffsetMs, $0.id) < ($1.startOffsetMs, $1.id)
        }) where recording.frameCount > 0 {
            guard let tail = finalFrameSamples[recording.id], (1...sampleRate).contains(tail),
                UInt32(exactly: recording.frameCount) != nil, recording.startOffsetMs >= 0
            else { throw StoreError.invalidAudio }
            let (start, invalidStart) = recording.startOffsetMs.multipliedReportingOverflow(by: sampleRate / 1_000)
            let (end, invalidEnd) = start.addingReportingOverflow((recording.frameCount - 1) * sampleRate + tail)
            guard !invalidStart, !invalidEnd else { throw StoreError.invalidAudio }
            let lower = max(start, pieces.last?.timeline.upperBound ?? 0)
            if lower < end {
                pieces.append(Piece(recordingID: recording.id, timeline: lower..<end, recordingStart: start))
            }
        }
        self.pieces = pieces
    }

    public func slices(in range: Range<Int>) -> [Slice] {
        guard !range.isEmpty else { return [] }
        var lower = 0
        var upper = pieces.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if pieces[middle].timeline.upperBound <= range.lowerBound {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return pieces[lower...].prefix { $0.timeline.lowerBound < range.upperBound }.map { piece in
            let timeline = piece.timeline.clamped(to: range)
            let recording = (timeline.lowerBound - piece.recordingStart)..<(timeline.upperBound - piece.recordingStart)
            return Slice(recordingID: piece.recordingID, timeline: timeline, recording: recording)
        }
    }
}
