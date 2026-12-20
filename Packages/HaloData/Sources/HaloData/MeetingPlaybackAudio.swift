import HaloCore

/// The audio layout for one visible, stopped meeting and its current redaction generation. Each read owns at most
/// one second of aligned samples and one decrypted source frame. The player owns and wipes scheduled chunks.
public struct MeetingPlaybackAudio: Sendable {
    public static let chunkSamples = SpeechAudioFormat.sampleRate

    private let store: LocalStore
    private let generation: Int
    private let tracks: [MeetingTrack: MeetingTrackLayout]
    public let meetingID: String
    public let sampleCount: Int

    public init(record: MeetingRecord, store: LocalStore) async throws {
        guard record.trashedAt == nil, [.done, .interrupted, .failed].contains(record.state),
            record.hasAudio
        else { throw StoreError.invalidAudio }

        let recordings = record.recordings.filter { $0.frameCount > 0 }
        var tails: [String: Int] = [:]
        for recording in recordings {
            try Task.checkCancellation()
            let tail = try await store.readMeetingPlaybackFrames(
                meetingID: record.id, recordingID: recording.id, redactionGeneration: record.redactionGeneration,
                first: recording.frameCount - 1, count: 1)
            tails[recording.id] = tail.count
            tail.zero()
        }
        let tracks = try Dictionary(grouping: recordings, by: \.track).mapValues {
            try MeetingTrackLayout(recordings: $0, finalFrameSamples: tails)
        }

        self.store = store
        generation = record.redactionGeneration
        self.tracks = tracks
        meetingID = record.id
        sampleCount = tracks.values.map(\.sampleCount).max() ?? 0
    }

    public func hasTrack(_ track: MeetingTrack) -> Bool { tracks[track] != nil }

    /// Read a chunk at any sample, including a seek in the middle of a frame. Missing tracks and gaps lend silence.
    public func read(track: MeetingTrack, at start: Int, count: Int = chunkSamples) async throws -> DecryptedSamples {
        try Task.checkCancellation()
        guard start >= 0, start < sampleCount, (1...Self.chunkSamples).contains(count)
        else { throw StoreError.invalidAudio }

        let range = start..<(start + min(count, sampleCount - start))
        let output = DecryptedSamples(count: range.count)
        guard let base = output.baseAddress else { throw StoreError.invalidAudio }
        for slice in tracks[track]?.slices(in: range) ?? [] {
            var offset = slice.recording.lowerBound
            while offset < slice.recording.upperBound {
                try Task.checkCancellation()
                let first = offset / Self.chunkSamples
                let frameOffset = offset % Self.chunkSamples
                let length = min(Self.chunkSamples - frameOffset, slice.recording.upperBound - offset)
                let source = try await store.readMeetingPlaybackFrames(
                    meetingID: meetingID, recordingID: slice.recordingID, redactionGeneration: generation,
                    first: first, count: 1)
                defer { source.zero() }
                try Task.checkCancellation()
                let target = slice.timeline.lowerBound - start + offset - slice.recording.lowerBound
                guard frameOffset + length <= source.count,
                    source.withSamples(
                        in: frameOffset..<(frameOffset + length),
                        { samples in
                            _ = UnsafeMutableBufferPointer(start: base + target, count: length).update(
                                fromContentsOf: samples)
                        }) != nil
                else { throw StoreError.invalidAudio }
                offset += length
            }
        }
        return output
    }

    /// One stretch of a track, for timing the words of a line. The caller zeroes it. A read that fails leaves nothing.
    public func samples(track: MeetingTrack, in range: Range<Int>) async throws -> DecryptedSamples {
        let range = range.clamped(to: 0..<sampleCount)
        let output = DecryptedSamples(count: range.count)
        guard let base = output.baseAddress, !range.isEmpty else { throw StoreError.invalidAudio }
        do {
            var start = range.lowerBound
            while start < range.upperBound {
                let chunk = try await read(
                    track: track, at: start, count: min(Self.chunkSamples, range.upperBound - start))
                defer { chunk.zero() }
                let target = UnsafeMutableBufferPointer(start: base + start - range.lowerBound, count: chunk.count)
                guard chunk.withSamples(in: 0..<chunk.count, { _ = target.update(fromContentsOf: $0) }) != nil
                else { throw StoreError.invalidAudio }
                start += chunk.count
            }
        } catch {
            output.zero()
            throw error
        }
        return output
    }

    /// Keep only the peaks. Both envelopes use the common timeline so either contour can share the same ruler.
    public func envelope(for track: MeetingTrack) async throws -> WaveformEnvelope {
        guard hasTrack(track) else { return WaveformEnvelope() }
        var envelope = WaveformEnvelope()
        var start = 0
        while start < sampleCount {
            let chunk = try await read(track: track, at: start)
            guard chunk.withSamples(in: 0..<chunk.count, { envelope.append($0) }) != nil
            else { throw StoreError.invalidAudio }
            start += chunk.count
            chunk.zero()
        }
        envelope.finish()
        return envelope
    }
}
