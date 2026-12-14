import Foundation

/// The transcript player's speeds (add-transcript-player D2): the quarter steps from 0.5x to 2x that podcast and video
/// players share, plus 3x for skimming. 5x is not offered (speech at five times is not intelligible with a
/// time-stretch). Pitch is kept by the player's time pitch unit.
public enum PlaybackSpeed: Double, CaseIterable, Sendable, Codable, Comparable {
    case half = 0.5
    case threeQuarters = 0.75
    case normal = 1
    case oneAndAQuarter = 1.25
    case oneAndAHalf = 1.5
    case oneAndThreeQuarters = 1.75
    case double = 2
    case triple = 3

    /// The rate for `AVAudioUnitTimePitch.rate`.
    public var rate: Double { rawValue }

    /// The speed's place on the notched slider, 0 to 7, evenly spaced by index rather than by value (D11).
    public var notch: Int { Self.allCases.firstIndex(of: self) ?? 2 }

    /// The speed at `notch`, clamped to the first and last notch.
    public init(notch: Int) {
        let index = min(max(notch, 0), Self.allCases.count - 1)
        self = Self.allCases[index]
    }

    /// The speed stored under a defaults key; a missing or unknown value is 1x.
    public init(storedValue: Double?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .normal
    }

    /// One step faster, clamped at 3x (`]`).
    public func faster() -> PlaybackSpeed { Self(notch: notch + 1) }

    /// One step slower, clamped at 0.5x (`[`).
    public func slower() -> PlaybackSpeed { Self(notch: notch - 1) }

    /// The speeds the slider labels under their notches (D11).
    public static let labelled: [PlaybackSpeed] = [.half, .normal, .double, .triple]

    /// "1.5×" in en_US, "1,5×" in de_DE: the locale's decimal separator and the multiplication sign.
    public func label(locale: Locale = .current) -> String { number(locale: locale) + "\u{00D7}" }

    /// The VoiceOver value, with a Latin x because voices read the multiplication sign inconsistently (D14).
    public func accessibilityValue(locale: Locale = .current) -> String { number(locale: locale) + "x" }

    private func number(locale: Locale) -> String {
        rawValue.formatted(.number.locale(locale).precision(.fractionLength(0...2)).grouping(.never))
    }

    public static func < (lhs: PlaybackSpeed, rhs: PlaybackSpeed) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Which kind of recording a player plays; the speed is remembered per kind (D2).
public enum PlaybackKind: String, CaseIterable, Sendable, Codable {
    case dictation
    case meeting

    /// The plain setting that remembers this kind's speed, beside the view-mode memory (`library.mode.<section>`).
    public var speedDefaultsKey: String { "player.speed.\(rawValue)" }
}
