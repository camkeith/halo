import AppKit

/// One tick of the elapsed-time ruler under the waveform (add-transcript-player D10), in points from the contour's
/// leading edge. Labels are elapsed times ("0:07"), never clock times.
public struct PlayerTick: Equatable, Sendable {
    public var x: Double
    public var isMajor: Bool
    public var label: String?

    public init(x: Double, isMajor: Bool, label: String?) {
        self.x = x
        self.isMajor = isMajor
        self.label = label
    }
}

/// A chapter band on the ruler (D10, owner rule MEETING CHAPTERS ON THE TIMELINE). Dictations pass none.
public struct PlayerSegment: Equatable, Sendable {
    public var start: Double
    public var end: Double
    /// Machine words (New York), or the first words said when `isSpoken` (SF Pro).
    public var title: String
    /// The title is people's words (add-meeting-replay D9), drawn in SF Pro.
    public var isSpoken: Bool

    public init(start: Double, end: Double, title: String, isSpoken: Bool = false) {
        self.start = start
        self.end = end
        self.title = title
        self.isSpoken = isSpoken
    }
}

/// A decision or action item standing on the chapter bar as a small ink tick, never gold.
public struct PlayerMark: Equatable, Sendable {
    public enum Kind: String, Sendable { case decision, actionItem }
    public var time: Double
    public var kind: Kind

    public init(time: Double, kind: Kind) {
        self.time = time
        self.kind = kind
    }

    /// "Decision at 14:10".
    public var accessibilityLabel: String {
        (kind == .decision ? "Decision at " : "Action item at ") + PlayerTime.elapsed(time)
    }
}

/// What the reading text shows for one playback position: the end of the played prefix (UTF-16) and the current word.
public struct ReadingHighlight: Equatable, Sendable {
    public var playedUpperBound: Int
    public var current: NSRange?
    /// The current word's audio length in milliseconds, for the glide cap.
    public var currentMilliseconds: Int

    public init(playedUpperBound: Int, current: NSRange?, currentMilliseconds: Int = 0) {
        self.playedUpperBound = playedUpperBound
        self.current = current
        self.currentMilliseconds = currentMilliseconds
    }
}

/// The player's values (add-transcript-player D7, D11). Time and samples stay with the app's player, which the view
/// reads through `TranscriptPlaybackSource` once per frame while playing.
public struct TranscriptPlayerState: Equatable, Sendable {
    public enum Availability: Equatable, Sendable {
        /// Samples are being read: the row keeps its height and shows a flat centerline after 300 ms.
        case loading
        case ready
    }

    public var id: String
    public var availability: Availability
    /// Seconds of audio.
    public var duration: Double
    public var isPlaying: Bool
    /// Highlighting is on: playing, or paused after the start (D12).
    public var isEngaged: Bool
    /// 0 to 7, evenly spaced by index (D11).
    public var speedNotch: Int
    /// The eight speeds' chip labels ("0.5×" ... "3×") in the user's locale.
    public var speedLabels: [String]
    /// The eight VoiceOver values ("0.5x" ... "3x").
    public var speedValues: [String]
    /// Bumped when the envelope or the timeline changes, so the view redraws its contour and asks for words again.
    public var version: Int
    /// True when the transcript has a usable word timeline (the hover read-out shows words, a word click seeks).
    public var timed: Bool
    /// "Play dictation" or "Play meeting".
    public var playLabel: String
    /// "Pause dictation" or "Pause meeting".
    public var pauseLabel: String
    /// A word click while paused or idle armed Play there (D12).
    public var armedFromWord: Bool
    /// Bumped by every seek, so the reading text follows again after one (D12).
    public var seeks: Int
    public var segments: [PlayerSegment]
    public var marks: [PlayerMark]
    public var meetingTracks: Bool

    public init(
        id: String, availability: Availability = .ready, duration: Double, isPlaying: Bool = false,
        isEngaged: Bool = false, speedNotch: Int = 2, speedLabels: [String] = PlayerSpeeds.labels,
        speedValues: [String] = PlayerSpeeds.values, version: Int = 0, timed: Bool = false,
        playLabel: String = "Play dictation", pauseLabel: String = "Pause dictation", armedFromWord: Bool = false,
        seeks: Int = 0, segments: [PlayerSegment] = [], marks: [PlayerMark] = [], meetingTracks: Bool = false
    ) {
        self.id = id
        self.availability = availability
        self.duration = duration
        self.isPlaying = isPlaying
        self.isEngaged = isEngaged
        self.speedNotch = speedNotch
        self.speedLabels = speedLabels
        self.speedValues = speedValues
        self.version = version
        self.timed = timed
        self.playLabel = playLabel
        self.pauseLabel = pauseLabel
        self.armedFromWord = armedFromWord
        self.seeks = seeks
        self.segments = segments
        self.marks = marks
        self.meetingTracks = meetingTracks
    }

    public var speedLabel: String { speedLabels.indices.contains(speedNotch) ? speedLabels[speedNotch] : "1\u{00D7}" }
    public var speedValue: String { speedValues.indices.contains(speedNotch) ? speedValues[speedNotch] : "1x" }
    public var rate: Double { PlayerSpeeds.rates.indices.contains(speedNotch) ? PlayerSpeeds.rates[speedNotch] : 1 }

    /// The Play tooltip (D11, D12).
    public var playTooltip: String {
        if isPlaying { return "Pause (Space)" }
        return armedFromWord
            ? "Play (Space). Plays from the word you clicked."
            : (timed ? "Play (Space). Click any word to start there." : "Play (Space)")
    }

    /// "4 seconds of 12" (whole seconds, so it changes once a second).
    public static func spokenPosition(_ position: Double, of duration: Double) -> String {
        let total = Int(max(duration, 0).rounded())
        let at = Int(min(max(position, 0), max(duration, 0)).rounded(.down))
        return "\(at) seconds of \(total)"
    }
}

/// The default speed labels in en_US; the app passes the user's locale's labels.
public enum PlayerSpeeds {
    public static let labels = ["0.5", "0.75", "1", "1.25", "1.5", "1.75", "2", "3"].map { $0 + "\u{00D7}" }
    public static let values = ["0.5", "0.75", "1", "1.25", "1.5", "1.75", "2", "3"].map { $0 + "x" }
    /// The notches labelled under the slider: 0.5×, 1×, 2× and 3× (owner rule PLAYBACK SPEED CONTROL).
    public static let labelledNotches = [0, 2, 6, 7]
    /// The eight rates, matching HaloCore's `PlaybackSpeed`.
    public static let rates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3]
    public static let normalNotch = 2
}

/// Elapsed times inside a recording: `m:ss`, `h:mm:ss` from one hour (CLOCK TIMES: never a clock time).
public enum PlayerTime {
    public static func elapsed(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        let pad = { (value: Int) in value < 10 ? "0\(value)" : "\(value)" }
        return hours > 0 ? "\(hours):\(pad(minutes)):\(pad(rest))" : "\(minutes):\(pad(rest))"
    }

    /// "0:04 / 0:12".
    public static func position(_ position: Double, of duration: Double) -> String {
        "\(elapsed(min(max(position, 0), max(duration, 0)))) / \(elapsed(duration))"
    }
}

/// What the player sends back (D11 to D13).
public struct TranscriptPlayerActions: Sendable {
    public var play: @MainActor @Sendable () -> Void
    public var pause: @MainActor @Sendable () -> Void
    /// Seconds into the recording.
    public var seek: @MainActor @Sendable (Double) -> Void
    public var setSpeedNotch: @MainActor @Sendable (Int) -> Void
    /// A drag on the contour began (true) or ended (false): audio pauses during the drag and resumes after.
    public var scrubbing: @MainActor @Sendable (Bool) -> Void
    /// The pointer or a click reached the player or a word: start the word timing pass now (D6).
    public var engage: @MainActor @Sendable () -> Void
    /// The word at this UTF-16 location in the reading text: seek there and play (`play` true: a click while playing,
    /// Play from Here), or move only the playhead and arm Play (`play` false: a click while idle or paused, D12).
    public var playFromText: @MainActor @Sendable (_ location: Int, _ play: Bool) -> Void

    public init(
        play: @escaping @MainActor @Sendable () -> Void = {}, pause: @escaping @MainActor @Sendable () -> Void = {},
        seek: @escaping @MainActor @Sendable (Double) -> Void = { _ in },
        setSpeedNotch: @escaping @MainActor @Sendable (Int) -> Void = { _ in },
        scrubbing: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        engage: @escaping @MainActor @Sendable () -> Void = {},
        playFromText: @escaping @MainActor @Sendable (Int, Bool) -> Void = { _, _ in }
    ) {
        self.play = play
        self.pause = pause
        self.seek = seek
        self.setSpeedNotch = setSpeedNotch
        self.scrubbing = scrubbing
        self.engage = engage
        self.playFromText = playFromText
    }
}

/// The app's player as the view reads it once per frame while playing (D10): the smooth position and the derived
/// geometry. Samples never cross this seam, only peaks and words.
@MainActor public protocol TranscriptPlaybackSource: AnyObject {
    /// Seconds into the recording, interpolated between polls while playing.
    var playbackPosition: Double { get }
    /// One height from 0 to 1 per column of the contour.
    func waveformLevels(columns: Int) -> [Double]
    func secondaryWaveformLevels(columns: Int) -> [Double]
    func rulerTicks(width: Double) -> [PlayerTick]
    /// Up to six words spoken at `seconds`, for the hover read-out; empty when untimed.
    func spokenWords(near seconds: Double) -> [String]
    /// The reading text's highlight at `seconds`; nil when untimed.
    func readingHighlight(at seconds: Double) -> ReadingHighlight?
    /// The start of the word at UTF-16 `location`, in seconds; nil when untimed or not a word.
    func wordStart(at location: Int) -> Double?
    /// The start of the next (`forward`) or previous timed word from `seconds`; nil when untimed or past the ends.
    func wordStart(from seconds: Double, forward: Bool) -> Double?
}

extension TranscriptPlaybackSource {
    public func secondaryWaveformLevels(columns: Int) -> [Double] { [] }
}
