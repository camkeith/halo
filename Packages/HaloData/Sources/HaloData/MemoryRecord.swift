import Foundation
import HaloCore

public enum MemoryKind: String, Sendable {
    case fact
    /// A wish about how Halo should answer. Only the owner's own words, and only after Save.
    case preference
}

/// How a memory's words were made (add-agent-memory D2). `told` and `typed` are the owner's own words.
public enum MemoryMade: String, Sendable {
    case told, typed, taken
}

/// A calendar day in the time zone it was said in, and how exactly it was said. A month or a year is its first day.
public struct MemoryDate: Equatable, Sendable {
    public enum Precision: String, Sendable {
        case day, month, year
        /// The owner did not say when: at the latest on this day.
        case by
    }

    /// `YYYY-MM-DD`.
    public let day: String
    public let precision: Precision
    public let zone: String

    init(day: String, precision: Precision, zone: String) {
        self.day = day
        self.precision = precision
        self.zone = zone
    }

    public init(_ date: Date, _ precision: Precision = .day, in zone: TimeZone = .current) {
        let day = Self.day(of: date, in: zone)
        let first =
            switch precision {
            case .day, .by: day
            case .month: "\(day.dropLast(3))-01"
            case .year: "\(day.dropLast(6))-01-01"
            }
        self.init(day: first, precision: precision, zone: zone.identifier)
    }

    /// The start that the owner's own words end with, such as "since March 3" or "since 2024". Nil for anything that is
    /// not a past day, month or year: no date is guessed.
    static func said(in words: String, now: Date, in zone: TimeZone, calendar: Calendar = .current) -> MemoryDate? {
        guard let match = words.firstMatch(of: /(?i)\bsince\s+(.+?)[\s.!]*$/) else { return nil }
        var calendar = Calendar.gregorian(matching: calendar)
        calendar.timeZone = zone
        let phrase = String(match.1)
        if phrase.wholeMatch(of: /\d{4}/) != nil {
            guard let year = calendar.date(from: DateComponents(year: Int(phrase))), year <= now else { return nil }
            return MemoryDate(year, .year, in: zone).ifPlausible
        }
        guard let span = DateResolver(calendar: calendar).resolveRange(phrase, now: now, preference: .recent),
            span.start <= now
        else { return nil }
        let units: [(Calendar.Component, Precision)] = [(.day, .day), (.month, .month), (.year, .year)]
        return units.first { calendar.dateInterval(of: $0.0, for: span.start) == span }.flatMap {
            MemoryDate(span.start, $0.1, in: zone).ifPlausible
        }
    }

    /// Nil outside the years 1000 to 9999. Days are also compared as text, which needs four digits.
    var ifPlausible: MemoryDate? { day.utf8.count == 10 && day >= "1000" ? self : nil }

    /// The calendar day of an instant as memories compare them.
    public static func day(of date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The part of a day that this date says something about.
    func unit(of day: String) -> Substring {
        switch precision {
        case .day, .by: day[...]
        case .month: day.prefix(7)
        case .year: day.prefix(4)
        }
    }

    /// Whether `day` is before, in or after the day, month or year this date names.
    fileprivate func order(_ day: String) -> ComparisonResult {
        let (asked, named) = (unit(of: day), unit(of: self.day))
        return asked == named ? .orderedSame : asked < named ? .orderedAscending : .orderedDescending
    }
}

/// Where a version's words came from.
public struct MemorySource: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case note, meeting, dictation, ask
        /// Typed or dictated in Memory.
        case typed
        /// The owner kept the fact when its item was deleted.
        case kept
    }

    public let kind: Kind
    /// The item's id, or the message version's for `ask`. Nil for `typed` and `kept`.
    public let id: String?
    public let revision: String?
    public let blockID: String?
    /// The exact place in UTF-16 units, while it is known.
    public let range: Range<Int>?
    public let observedAt: Date
    public let taint: TaintLabel
    /// Read from the item, never stored.
    public let isInTrash: Bool
    /// The library has no such item (any more), so it proves nothing.
    public let isMissing: Bool
}

/// One stored version of a memory. It is never edited: a change adds versions (add-agent-memory D1).
public struct MemoryVersion: Equatable, Sendable, Identifiable {
    /// What is certain about one day (D3).
    public enum Standing: Int, Sendable {
        case no, possible, certain
    }

    public let id: String
    /// The same for every version of one memory.
    public let memoryID: String
    public let kind: MemoryKind
    public let words: String
    public let made: MemoryMade
    public let taint: TaintLabel
    public let from: MemoryDate
    /// The first day it was no longer true.
    public let until: MemoryDate?
    public let recordedAt: Date
    /// When Halo stopped believing this version. It answers nothing from then on.
    public let expiredAt: Date?
    public let sources: [MemorySource]

    /// The current version: believed, and true until further notice.
    public var isOpen: Bool { expiredAt == nil && until == nil }

    /// False while everything that is left of a taken fact's sources is in Trash. One whose last item reached the end of
    /// its keeping time stays usable, and the owner's own words do not depend on their source.
    public var isUsable: Bool {
        let left = sources.filter { !$0.isMissing }
        return made != .taken || left.isEmpty || !left.allSatisfy(\.isInTrash)
    }

    /// Whether the words were true on a calendar day, as far as the dates prove it.
    public func standing(on day: String) -> Standing {
        Standing(rawValue: min(started(by: day).rawValue, stillTrue(on: day).rawValue)) ?? .no
    }

    /// Whether the words may have been true on some day of a period, both days included.
    public func touches(_ days: ClosedRange<String>) -> Bool {
        started(by: days.upperBound) != .no && stillTrue(on: days.lowerBound) != .no
    }

    private func started(by day: String) -> Standing {
        switch (from.precision, from.order(day)) {
        case (.by, .orderedAscending): .possible
        case (_, .orderedAscending): .no
        case (.month, .orderedSame), (.year, .orderedSame): .possible
        default: .certain
        }
    }

    private func stillTrue(on day: String) -> Standing {
        guard let until else { return .certain }
        return switch (until.precision, until.order(day)) {
        case (.by, .orderedAscending): .possible
        case (_, .orderedAscending): .certain
        case (.month, .orderedSame), (.year, .orderedSame): .possible
        default: .no
        }
    }
}

/// Where the words of a new memory stand. The store reads the trust label itself and takes no caller's word for it.
public enum MemoryOrigin: Sendable {
    /// In a sent Ask message. `edited` holds the marks of the words when the owner changed them on the Save card.
    case asked(versionID: String, range: Range<Int>, edited: [AskInputSpan]? = nil)
    /// Typed, dictated or pasted in Memory's editor.
    case typed([AskInputSpan])
    /// Chosen in an item. It can only become a fact, and goes when its last item is deleted. `edited` holds the marks of
    /// the words when the owner changed them: a part from outside makes the fact one from outside. Without it the words
    /// must be in the item, or they count as from outside.
    case taken(MemoryItem, edited: [AskInputSpan]? = nil)
}

/// A place in the library that a fact was taken from.
public struct MemoryItem: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case note, meeting, dictation
    }

    public var kind: Kind
    public var id: String
    public var blockID: String?
    public var range: Range<Int>?
    /// The note version that `range` is in. After a newer one the range means nothing, and the whole note counts.
    public var revision: String?

    public init(_ kind: Kind, id: String, blockID: String? = nil, range: Range<Int>? = nil, revision: String? = nil) {
        self.kind = kind
        self.id = id
        self.blockID = blockID
        self.range = range
        self.revision = revision
    }
}

/// What was sent or spoken to make memories, so that search does not offer it beside them.
public struct MemoryMessages: Sendable {
    var texts: [String: String] = [:]
    /// Dictations that say the words of their memory and nothing else.
    var spokenWords: Set<String> = []

    public init() {}

    public var count: Int { texts.count }
    public var isEmpty: Bool { texts.isEmpty }

    /// The whole message or dictation is the request, or only its words. One that says more stays evidence.
    public func isRequest(_ id: String) -> Bool {
        spokenWords.contains(id) || texts[id].flatMap { MemoryPlan.read(AskInput($0)) }?.isWholeMessage == true
    }
}

public enum MemorySaveResult: Equatable, Sendable {
    case saved(memoryID: String, changeSetID: String)
    /// The same words are an open memory of this kind. The owner's own words gained the new message as a source.
    case alreadySaved(memoryID: String)
}

/// The memory that came from a message, for the card under its reply.
public struct AskSavedMemory: Equatable, Sendable {
    public let memoryID: String
    public let kind: MemoryKind
    /// Set while Undo can still take it back: this message made it, and no answer has read it.
    public let undo: String?
    /// The owner chose Replace or Keep Both, here or in a sheet.
    public let hasAnsweredReplace: Bool

    public init(memoryID: String, kind: MemoryKind, undo: String?, hasAnsweredReplace: Bool = false) {
        self.memoryID = memoryID
        self.kind = kind
        self.undo = undo
        self.hasAnsweredReplace = hasAnsweredReplace
    }
}

/// Why a memory was not saved, changed or forgotten. Nothing was written.
public enum MemoryError: Error, Equatable {
    /// Only a fact in the owner's own unchanged words is saved without Save on a card.
    case needsSave
    /// Halo does not keep this kind of sentence (D2).
    case refused(MemoryRefusal)
    /// A preference with a part that the owner did not type or dictate.
    case notOwnWords
    /// An edit or an Undo would make two open memories with the same words.
    case saidByAnother
    case tooManyMemories
    case tooManyPreferences
    /// The memory has a known start after the given end.
    case endsBeforeStart
    /// A start, a change or an end after today. Halo would answer as if that day had come.
    case inFuture
    /// A year such as 203 or 12026, which is a slip of the keyboard.
    case notAYear
    /// No current memory with that id.
    case notFound
    /// Something changed since the owner was shown it: "This memory changed. Check it again."
    case changed
    /// The dictation is still being saved, so the library cannot erase it or follow it yet. It normally takes a moment;
    /// when its end could not be written, the next open does it.
    case stillSaving
}
