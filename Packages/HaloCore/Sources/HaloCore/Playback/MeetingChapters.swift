import Foundation

/// One chapter on a meeting's timeline (add-meeting-replay D6, D9). Made in memory from the summary's topics or from
/// the transcript, and never stored.
public struct MeetingChapter: Equatable, Sendable, Identifiable {
    public enum Source: Sendable {
        /// The chapter titled "Start" before a late first topic.
        case start
        /// A topic's heading: machine words.
        case topic
        /// The first words said: people's words.
        case firstWords
    }

    public var startMilliseconds: Int
    public var endMilliseconds: Int
    public var title: String
    public var source: Source
    public var id: Int { startMilliseconds }

    public init(startMilliseconds: Int, endMilliseconds: Int, title: String, source: Source) {
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.title = title
        self.source = source
    }
}

/// The chapter rules (add-meeting-replay D6 for topics, D9 for the transcript). Pure: no model, no store, no log.
public enum MeetingChapters {
    /// A topic line's heading and its earliest available citation.
    public struct Point: Equatable, Sendable {
        public var milliseconds: Int
        public var title: String

        public init(milliseconds: Int, title: String) {
            self.milliseconds = milliseconds
            self.title = title
        }
    }

    /// One transcript line. `speaker` is any key that is equal for the same speaker.
    public struct Turn: Equatable, Sendable {
        public var startMilliseconds: Int
        public var endMilliseconds: Int
        public var speaker: String
        public var text: String

        public init(startMilliseconds: Int, endMilliseconds: Int, speaker: String, text: String) {
            self.startMilliseconds = startMilliseconds
            self.endMilliseconds = endMilliseconds
            self.speaker = speaker
            self.text = text
        }
    }

    /// The first chapter's title when the first topic comes late (D6 rule 3).
    public static let startTitle = "Start"
    /// A meeting shorter than this gets no chapters from its transcript (D9).
    public static let transcriptMinimumMilliseconds = 300_000

    // MARK: - D6

    /// Chapters from the summary's topics. Points past the end or with no visible title are ignored. Fewer than two
    /// topic chapters give none: a meeting with one topic has no turn to show.
    public static func fromTopics(_ points: [Point], durationMilliseconds: Int) -> [MeetingChapter] {
        guard durationMilliseconds > 0 else { return [] }
        let sorted = points.enumerated()
            .filter { $0.element.milliseconds < durationMilliseconds && hasVisibleText($0.element.title) }
            .map {
                (
                    offset: $0.offset,
                    point: Point(milliseconds: max(0, $0.element.milliseconds), title: $0.element.title)
                )
            }
            .sorted { ($0.point.milliseconds, $0.offset) < ($1.point.milliseconds, $1.offset) }
            .map(\.point)
        guard let first = sorted.first else { return [] }

        // Rule 2: the shortest chapter.
        let shortest = max(20_000, durationMilliseconds / 50)
        // Rule 3: a first topic this close to the start begins at 0.
        var starts: [(milliseconds: Int, heading: String, source: MeetingChapter.Source)] = []
        if first.milliseconds <= max(60_000, shortest) {
            starts.append((0, first.title, .topic))
        } else {
            starts.append((0, startTitle, .start))
            starts.append((first.milliseconds, first.title, .topic))
        }
        for point in sorted.dropFirst() {
            guard let current = starts.last else { break }
            // Rule 1: the same heading again continues the chapter; a topic that comes back after another is new.
            // Headings are compared as they are shown, so two that differ only by spaces are one.
            if current.source == .topic, display(current.heading) == display(point.title) { continue }
            // Rule 2, measured from the start that is shown (0 for a first chapter moved there).
            if point.milliseconds - current.milliseconds < shortest { continue }
            starts.append((point.milliseconds, point.title, .topic))
        }
        // Rule 4.
        guard starts.count(where: { $0.source == .topic }) >= 2 else { return [] }
        return starts.enumerated().map { index, start in
            MeetingChapter(
                startMilliseconds: start.milliseconds,
                endMilliseconds: index + 1 < starts.count ? starts[index + 1].milliseconds : durationMilliseconds,
                title: start.source == .start ? startTitle : display(start.heading),
                source: start.source)
        }
    }

    // MARK: - The audio that is left

    /// `chapters` on a timeline of `milliseconds`: the audio that is left can end before the meeting did. Chapters
    /// that start at or after the end are left out and the last one ends at it. Fewer than two chapters that are not
    /// "Start" give none (rule 4: "Start" and one topic show no turn).
    public static func cut(_ chapters: [MeetingChapter], toMilliseconds milliseconds: Int) -> [MeetingChapter] {
        var kept = chapters.filter { $0.startMilliseconds < milliseconds }
        guard kept.count(where: { $0.source != .start }) >= 2 else { return [] }
        // Chapters follow each other, so only the last one can run past the end.
        kept[kept.count - 1].endMilliseconds = milliseconds
        return kept
    }

    /// The chapter that `milliseconds` lies in: the last one that started at or before it.
    public static func chapter(at milliseconds: Int, in chapters: [MeetingChapter]) -> MeetingChapter? {
        chapters.last { $0.startMilliseconds <= milliseconds }
    }

    // MARK: - D9

    /// At least this much silence on both sides starts a chapter.
    static let pauseMilliseconds = 8_000
    /// after the current chapter has run this long.
    static let afterPauseMilliseconds = 60_000
    /// A title takes this many words, or this many characters of text written without spaces.
    static let titleWords = 6
    static let titleCharacters = 16

    /// Chapters at long pauses and changes of speaker, titled with the first words said. A meeting under 5 minutes,
    /// or one that gives fewer than two chapters, gets none.
    public static func fromTranscript(_ turns: [Turn], durationMilliseconds: Int) -> [MeetingChapter] {
        guard durationMilliseconds >= transcriptMinimumMilliseconds else { return [] }
        let sorted = turns.enumerated()
            .filter { $0.element.startMilliseconds < durationMilliseconds && hasVisibleText($0.element.text) }
            .sorted {
                ($0.element.startMilliseconds, $0.offset) < ($1.element.startMilliseconds, $1.offset)
            }
            .map(\.element)
        guard !sorted.isEmpty else { return [] }

        let speakerRun = max(120_000, durationMilliseconds / 12)
        var groups: [(start: Int, lines: [String])] = [(0, [])]
        var latestEnd = Int.min
        var previousSpeaker: String?
        for turn in sorted {
            let start = max(0, turn.startMilliseconds)
            let run = start - groups[groups.count - 1].start
            let paused = latestEnd != Int.min && start - latestEnd >= pauseMilliseconds
            let speakerChanged = previousSpeaker.map { $0 != turn.speaker } ?? false
            if !groups[groups.count - 1].lines.isEmpty,
                (paused && run >= afterPauseMilliseconds) || (speakerChanged && run >= speakerRun)
            {
                groups.append((start, []))
            }
            groups[groups.count - 1].lines.append(turn.text)
            latestEnd = max(latestEnd, turn.endMilliseconds, start)
            previousSpeaker = turn.speaker
        }
        guard groups.count >= 2 else { return [] }
        return groups.enumerated().map { index, group in
            MeetingChapter(
                startMilliseconds: group.start,
                endMilliseconds: index + 1 < groups.count ? groups[index + 1].start : durationMilliseconds,
                title: firstWordsTitle(group.lines),
                source: .firstWords)
        }
    }

    /// The first six words of the first line with three or more words (or of the first line when none has), with an
    /// ellipsis when words were left out. Text written without spaces gives its first 16 characters.
    static func firstWordsTitle(_ lines: [String]) -> String {
        let chosen = lines.first { wordCount($0) >= 3 } ?? lines.first ?? ""
        let text = display(chosen)
        if isUnspacedText(text) {
            return text.count > titleCharacters ? String(text.prefix(titleCharacters)) + "\u{2026}" : text
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count > titleWords else { return words.joined(separator: " ") }
        return words.prefix(titleWords).joined(separator: " ") + "\u{2026}"
    }

    private static func wordCount(_ text: String) -> Int {
        let trimmed = display(text)
        return isUnspacedText(trimmed) ? trimmed.count : trimmed.split(whereSeparator: \.isWhitespace).count
    }

    // MARK: - Text

    /// Text written without spaces: no whitespace, in a script that does not separate words with spaces.
    private static func isUnspacedText(_ text: String) -> Bool {
        !text.contains(where: \.isWhitespace) && text.unicodeScalars.contains(where: isUnspaced)
    }

    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0E7F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF: true
        default: false
        }
    }

    private static func display(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether `text` has a character that draws: whitespace, controls, format characters (zero-width spaces and
    /// joiners, direction marks, tag characters), default ignorable code points (variation selectors, Hangul fillers,
    /// the combining grapheme joiner) and the blank Braille pattern do not count.
    public static func hasVisibleText(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let properties = scalar.properties
            return !properties.isWhitespace && !properties.isDefaultIgnorableCodePoint
                && properties.generalCategory != .format && properties.generalCategory != .control
                && scalar.value != 0x2800
        }
    }
}
