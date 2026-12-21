import Foundation

/// Places each word of a meeting track with a speaker (add-meeting-speakers D4). Pure; the turns come from
/// `SpeakerSeparation` with one speaker at a time.
///
/// - A word belongs to the turn it overlaps most (the earlier turn on a tie).
/// - A word that overlaps no turn takes the nearest turn within 500 ms, else no speaker.
/// - A single word inside a sentence that disagrees with both neighbours takes theirs, when both are less than the
///   segmenter's pause away; a one-word sentence ("Yes.") keeps its own speaker.
enum SpeakerAlignment {
    static let nearestMilliseconds = 500

    /// One speaker per word (nil when none was placed), in the order of `words`. `words` are in time order.
    static func speakers(for words: [TimedWord], turns: [SpeakerTurn]) -> [Int?] {
        let ordered = turns.filter { $0.end > $0.start }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var reach: [Int] = []
        reach.reserveCapacity(ordered.count)
        for turn in ordered { reach.append(max(reach.last ?? Int.min, turn.end)) }
        let placed = words.map { place($0, in: ordered, reach: reach) }
        return smooth(placed, words: words)
    }

    /// The turn a word overlaps most, else the nearest within 500 ms. `reach[i]` is the latest end of turns `0...i`.
    private static func place(_ word: TimedWord, in turns: [SpeakerTurn], reach: [Int]) -> Int? {
        let start = word.startMilliseconds
        let end = max(word.endMilliseconds, start)
        // Turns that start after `end + 500 ms` cannot be near; walk back from there while a turn can still reach.
        var upper = turns.count
        var low = 0
        while low < upper {
            let middle = (low + upper) / 2
            if turns[middle].start <= end + nearestMilliseconds { low = middle + 1 } else { upper = middle }
        }
        var best: (overlap: Int, index: Int)?
        var nearest: (distance: Int, index: Int)?
        var index = low - 1
        while index >= 0, reach[index] >= start - nearestMilliseconds {
            let turn = turns[index]
            let overlap = min(end, turn.end) - max(start, turn.start)
            // Walking back, `>=` and `<=` let the earlier turn win a tie.
            if overlap > 0, overlap >= best?.overlap ?? 0 { best = (overlap, index) }
            let distance = max(0, turn.start - end, start - turn.end)
            if distance <= nearestMilliseconds, distance <= nearest?.distance ?? Int.max { nearest = (distance, index) }
            index -= 1
        }
        if let best { return turns[best.index].speaker }
        return nearest.map { turns[$0.index].speaker }
    }

    /// A lone word inside a sentence whose two neighbours share another speaker takes theirs. Reads only the placed
    /// speakers, so one change never causes the next.
    private static func smooth(_ placed: [Int?], words: [TimedWord]) -> [Int?] {
        guard placed.count >= 3 else { return placed }
        var result = placed
        for index in 1..<(placed.count - 1) {
            guard let neighbour = placed[index - 1], placed[index + 1] == neighbour, placed[index] != neighbour
            else { continue }
            let word = words[index]
            let startsSentence = MeetingSegmenter.endsSentence(words[index - 1].text)
            if startsSentence && MeetingSegmenter.endsSentence(word.text) { continue }
            let pause = MeetingSegmenter.pauseMilliseconds
            guard word.startMilliseconds - words[index - 1].endMilliseconds < pause,
                words[index + 1].startMilliseconds - word.endMilliseconds < pause
            else { continue }
            result[index] = neighbour
        }
        return result
    }
}
