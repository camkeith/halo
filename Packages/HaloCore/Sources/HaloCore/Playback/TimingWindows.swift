import Foundation

/// The word timing pass's window plan (add-transcript-player D4). A stored recording is cut into windows of at most
/// 15 s (the batch limit) overlapping by 1 s, each decoded as its own `historyPass` job so a dictation waits for at
/// most one window. Each window owns the time from the midpoint of the overlap before it to the midpoint of the
/// overlap after it, and a word is kept from the window that owns its start, so every word appears once.
public enum TimingWindows {
    /// 15 s at 16 kHz.
    public static let maxSamples = 240_000
    /// 1 s at 16 kHz.
    public static let overlapSamples = 16_000
    /// A window shorter than this is padded with silence to it (1 s).
    public static let minimumSamples = 16_000

    /// One window over `start ..< end` (samples) owning `ownedStart ..< ownedEnd`.
    public struct Window: Sendable, Equatable {
        public var start: Int
        public var end: Int
        public var ownedStart: Int
        public var ownedEnd: Int

        public init(start: Int, end: Int, ownedStart: Int, ownedEnd: Int) {
            self.start = start
            self.end = end
            self.ownedStart = ownedStart
            self.ownedEnd = ownedEnd
        }

        public var count: Int { end - start }

        /// Samples of silence to append so the decoder gets at least 1 s.
        public var padding: Int { max(0, TimingWindows.minimumSamples - count) }
    }

    /// The windows covering `sampleCount` samples; empty for no samples.
    public static func plan(sampleCount: Int) -> [Window] {
        guard sampleCount > 0 else { return [] }
        let step = maxSamples - overlapSamples
        var windows: [Window] = []
        var start = 0
        while true {
            let end = min(start + maxSamples, sampleCount)
            windows.append(Window(start: start, end: end, ownedStart: 0, ownedEnd: end))
            if end == sampleCount { break }
            start += step
        }
        for index in windows.indices.dropLast() {
            let midpoint = (windows[index + 1].start + windows[index].end) / 2
            windows[index].ownedEnd = midpoint
            windows[index + 1].ownedStart = midpoint
        }
        windows[windows.count - 1].ownedEnd = sampleCount
        return windows
    }

    /// Joins each window's words (already in recording milliseconds) into one list: a word is kept only from the
    /// window that owns its start; starts never decrease and every end is at least its start.
    public static func stitch(_ results: [(window: Window, words: [TranscriptWord])]) -> [TranscriptWord] {
        let samplesPerMillisecond = SpeechAudioFormat.sampleRate / 1000
        var kept: [TranscriptWord] = []
        for (window, words) in results {
            let isLast = window.ownedEnd == results.last?.window.ownedEnd
            for word in words {
                let start = word.startMilliseconds * samplesPerMillisecond
                let inside =
                    start >= window.ownedStart && (start < window.ownedEnd || (isLast && start <= window.ownedEnd))
                if inside { kept.append(word) }
            }
        }
        kept.sort { $0.startMilliseconds < $1.startMilliseconds }
        return monotonic(kept)
    }

    /// Clamps `words` so starts never decrease and every end is at least its start.
    public static func monotonic(_ words: [TranscriptWord]) -> [TranscriptWord] {
        var previousStart = 0
        return words.map { word in
            var word = word
            word.startMilliseconds = max(word.startMilliseconds, previousStart, 0)
            word.endMilliseconds = max(word.endMilliseconds, word.startMilliseconds)
            previousStart = word.startMilliseconds
            return word
        }
    }
}
