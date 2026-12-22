import Foundation

/// The kind of writing a dictation belongs to (add-writing-styles-and-languages D1). The kind comes from the app the
/// text goes to; apps in "Keep my wording in" get no style at all, whatever their kind, so code editors and terminals
/// are not a kind of their own.
public enum WritingKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case email, workChat, personal, other

    public var id: String { rawValue }

    /// The name Settings, the sheet and every notice use.
    public var title: String {
        switch self {
        case .email: "Email"
        case .workChat: "Work chat"
        case .personal: "Personal messages"
        case .other: "Everywhere else"
        }
    }

    /// The name inside a sentence, as the learning notice reads it ("in personal messages").
    public var sentenceName: String {
        switch self {
        case .email: "email"
        case .workChat: "work chat"
        case .personal: "personal messages"
        case .other: "everywhere else"
        }
    }

    /// The kinds that learn a habit (D8). `other` mixes unrelated apps, so it never collects a sign.
    public static let learning: [WritingKind] = [.email, .workChat, .personal]

    /// Whether this kind lists apps of its own. Everywhere else is the fallback and has no list.
    public var hasApps: Bool { self != .other }

    /// The apps Halo puts in this kind out of the box (D1).
    ///
    /// Slack (`com.tinyspeck.slackmacgap`), Zoom (`us.zoom.xos`), WhatsApp (`net.whatsapp.WhatsApp`) and Messages
    /// (`com.apple.MobileSMS`) were read from the copies installed on the development Mac. Teams, Telegram, Signal and
    /// Discord are not installed there; their ids come from each vendor's own documentation and are unverified against
    /// a running copy. A wrong id costs nothing: that app simply falls to Everywhere else, and the owner can move it.
    /// Teams has shipped under two ids over its versions, so both are listed. Linear is left out on purpose: it holds
    /// issue descriptions as much as comments.
    public var defaultBundleIDs: Set<String> {
        switch self {
        case .email: CleanupRouting.emailBundleIDs
        case .workChat: ["com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams", "us.zoom.xos"]
        case .personal:
            [
                "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "org.telegram.desktop",
                "org.whispersystems.signal-desktop", "com.hnc.Discord",
            ]
        case .other: []
        }
    }

    /// The kind an app belongs to out of the box, or nil when nothing names it (then it is Everywhere else).
    public static func defaultKind(forBundleID bundleID: String) -> WritingKind? {
        learning.first { $0.defaultBundleIDs.contains(bundleID) }
    }
}

/// What happens to a single final "." (D2). `longer` keeps it in anything but a one-sentence, one-line message, which
/// is what a work chat wants: a quick line loses it, a paragraph keeps it.
public enum FinalPeriod: String, Codable, Sendable, CaseIterable, Identifiable {
    case keep, longer, never

    public var id: String { rawValue }

    /// The sheet's radio titles.
    public var title: String {
        switch self {
        case .keep: "Keep it"
        case .longer: "Leave it out of one-sentence messages"
        case .never: "Leave it out"
        }
    }

    /// How a kind's summary line names it; nil for `keep`, which needs no words.
    public var summaryPhrase: String? {
        switch self {
        case .keep: nil
        case .longer: "no period on one-liners"
        case .never: "no final period"
        }
    }
}

/// How Halo writes one kind of writing (D2): the preset the cleanup model is told about, what happens to a final
/// period, and whether sentences start in lowercase.
public struct WritingStyle: Codable, Sendable, Equatable {
    public var preset: CleanupStyle
    public var finalPeriod: FinalPeriod
    public var lowercase: Bool

    public init(preset: CleanupStyle, finalPeriod: FinalPeriod, lowercase: Bool) {
        self.preset = preset
        self.finalPeriod = finalPeriod
        self.lowercase = lowercase
    }

    /// The shipped style of a kind (D2). Only the final period and Casual differ from today's Standard, and only in
    /// the named chat apps.
    public static func defaults(for kind: WritingKind) -> WritingStyle {
        switch kind {
        case .email: WritingStyle(preset: .standard, finalPeriod: .keep, lowercase: false)
        case .workChat: WritingStyle(preset: .standard, finalPeriod: .longer, lowercase: false)
        case .personal: WritingStyle(preset: .casual, finalPeriod: .never, lowercase: false)
        case .other: WritingStyle(preset: .standard, finalPeriod: .keep, lowercase: false)
        }
    }

    /// Very casual means no final period and lowercase sentence starts, as it does today; the sheet shows those two
    /// rows set and disabled.
    public static func forced(by preset: CleanupStyle) -> WritingStyle? {
        preset == .veryCasual ? WritingStyle(preset: .veryCasual, finalPeriod: .never, lowercase: true) : nil
    }

    /// The style in use for a kind: the owner's choice, else a learned habit, else the default, field by field (D3). A
    /// Very casual preset forces the other two fields, and the preset is never learned.
    public static func resolve(kind: WritingKind, choice: StyleChoice?, habits: StyleHabits = .none) -> WritingStyle {
        let fallback = defaults(for: kind)
        let preset = choice?.preset ?? fallback.preset
        if let forced = forced(by: preset) { return forced }
        return WritingStyle(
            preset: preset,
            finalPeriod: choice?.finalPeriod ?? habits.habit(kind, .finalPeriod)?.value.finalPeriod
                ?? fallback.finalPeriod,
            lowercase: choice?.lowercase ?? habits.habit(kind, .lowercase)?.value.lowercase ?? fallback.lowercase)
    }

    /// The summary Settings shows for a kind, for example "Casual, no final period".
    public var summary: String {
        var parts = [presetTitle]
        if let phrase = finalPeriod.summaryPhrase, preset != .veryCasual { parts.append(phrase) }
        if lowercase, preset != .veryCasual { parts.append("lowercase") }
        return parts.joined(separator: ", ")
    }

    private var presetTitle: String {
        switch preset {
        case .standard: "Standard"
        case .casual: "Casual"
        case .veryCasual: "Very casual"
        }
    }
}

/// How much of a writing style reaches a dictation in one language. The cleanup model and the email layout run in
/// English alone; the final "." and capitals exist in every other language Halo writes except Japanese and Chinese.
public enum StyleReach: Sendable, Equatable {
    case full, punctuation, none

    public init(_ language: DictationLanguage) {
        switch language {
        case .en: self = .full
        case .ja, .zh: self = .none
        default: self = .punctuation
        }
    }
}

/// What the owner chose for one kind: a nil field means they have not chosen it, so a habit or the default decides
/// (D3). Stored as JSON under `cleanup.kindStyles`.
public struct StyleChoice: Codable, Sendable, Equatable {
    public var preset: CleanupStyle?
    public var finalPeriod: FinalPeriod?
    public var lowercase: Bool?

    public init(preset: CleanupStyle? = nil, finalPeriod: FinalPeriod? = nil, lowercase: Bool? = nil) {
        self.preset = preset
        self.finalPeriod = finalPeriod
        self.lowercase = lowercase
    }

    /// Nothing is chosen, so the kind can be dropped from the stored map.
    public var isEmpty: Bool { preset == nil && finalPeriod == nil && lowercase == nil }
}
