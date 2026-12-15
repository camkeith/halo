/// Speech time from token onsets (add-speech-timing D1): each token covers the 80 ms encoder frame at its onset,
/// tokens join into one run while the gap after the run is under 1 s, and speech time is the sum of the runs.
public enum SpeechTime {
    /// One Parakeet encoder frame.
    public static let frameMilliseconds = 80
    /// A gap this long or longer after a run starts a new run (the meetings pause rule).
    public static let bridgeMilliseconds = 1_000

    /// Speech time in whole milliseconds for token onsets in seconds, in any order.
    /// Invalid onsets are ignored. Returns nil when none can describe a frame.
    public static func milliseconds(tokenStarts: [Double]) -> Int? {
        let starts: [Int] = tokenStarts.compactMap { onset in
            guard onset >= 0, let start = Int(exactly: (onset * 1_000).rounded()),
                start <= Int.max - frameMilliseconds
            else { return nil }
            return start
        }.sorted()
        guard let first = starts.first else { return nil }
        var total = 0
        var runStart = first
        var runEnd = first + frameMilliseconds
        for start in starts.dropFirst() {
            if start - runEnd < bridgeMilliseconds {
                runEnd = max(runEnd, start + frameMilliseconds)
            } else {
                total += runEnd - runStart
                runStart = start
                runEnd = start + frameMilliseconds
            }
        }
        return total + (runEnd - runStart)
    }
}
