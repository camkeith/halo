import Foundation

/// Pure occurrence matching over eligible candidates provided by the caller. It neither
/// merges entity records nor grants authority to use an address outside the graph.
enum GraphResolver {
    enum Kind: String, Sendable {
        case person, organization, project, topic, place, event
    }

    enum Form: Sendable {
        case fullName, firstName, asr
    }

    struct SourceKey: Equatable, Sendable {
        let scope: String
        let value: String
    }

    struct Alias: Sendable {
        let name: String
        let scope: String?
        let confirmed: Bool
    }

    struct Address: Sendable {
        let value: String
        let scope: String?
        let confirmed: Bool
    }

    struct Candidate: Sendable {
        let id: String
        let kind: Kind
        let name: String
        var keys: [SourceKey] = []
        var aliases: [Alias] = []
        var addresses: [Address] = []
    }

    struct DistinctPair: Hashable, Sendable {
        private let first: String
        private let second: String

        init(_ first: String, _ second: String) {
            self.first = min(first, second)
            self.second = max(first, second)
        }
    }

    struct Occurrence: Sendable {
        let kind: Kind
        let name: String
        var form: Form = .fullName
        var scope: String?
        var address: String?
        var key: SourceKey?
        var authoredID: String?
        var attendeeIDs: Set<String> = []
        var knownID: String?
    }

    /// Caller-projected evidence only. Each history entry maps a Person ID to the IDs it
    /// co-occurred with before this episode, using only still-eligible evidence.
    struct ContactsFallback: Sendable {
        var enabled = false
        let seededPersonIDs: Set<String>
        let priorEligibleCoOccurrences: [String: Set<String>]
    }

    enum Result: Equatable, Sendable {
        case linked(String)
        case unresolved([String])
    }

    static let normalizationVersion = 1
    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let honorifics: Set<Substring> = ["dr", "mr", "mrs", "ms", "mx", "prof"]
    private static let fuzzyLimit = 8

    static func nameKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .precomposedStringWithCanonicalMapping
    }

    static func resolve(
        _ occurrence: Occurrence, candidates: [Candidate], distinct: Set<DistinctPair> = [],
        contactsFallback: ContactsFallback? = nil
    ) -> Result {
        let compatible = candidates.filter { $0.kind == occurrence.kind }
        func isDistinctFromKnown(_ id: String) -> Bool {
            guard let knownID = occurrence.knownID else { return false }
            return distinct.contains(DistinctPair(knownID, id))
        }
        func choose(_ ids: Set<String>) -> Result {
            guard ids.count == 1, let id = ids.first else { return .unresolved(ids.sorted()) }
            return isDistinctFromKnown(id) ? .unresolved([id]) : .linked(id)
        }

        if let id = occurrence.authoredID {
            return choose(compatible.contains { $0.id == id } ? [id] : [])
        }
        if let key = occurrence.key, key.scope == occurrence.scope {
            let matches = Set(compatible.filter { $0.keys.contains(key) }.map(\.id))
            if !matches.isEmpty { return choose(matches) }
        }

        let name = nameKey(occurrence.name)
        func matchesAlias(_ candidate: Candidate) -> Bool {
            candidate.aliases.contains {
                $0.confirmed && ($0.scope == nil || $0.scope == occurrence.scope) && nameKey($0.name) == name
            }
        }
        if occurrence.form == .firstName {
            guard occurrence.kind == .person, !name.isEmpty, !name.contains(" ") else { return .unresolved([]) }
            let attendees = Set(
                compatible.filter {
                    occurrence.attendeeIDs.contains($0.id)
                        && (nameKey($0.name).split(separator: " ").first == name[...] || matchesAlias($0))
                }.map(\.id))
            // Neither Contacts nor an address can break an attendee tie or override a conflict.
            if !attendees.isEmpty { return choose(attendees) }
            guard let contactsFallback, contactsFallback.enabled else { return .unresolved([]) }
            let matches = Set(
                compatible.filter { candidate in
                    guard contactsFallback.seededPersonIDs.contains(candidate.id), !isDistinctFromKnown(candidate.id),
                        let prior = contactsFallback.priorEligibleCoOccurrences[candidate.id],
                        !prior.isDisjoint(with: occurrence.attendeeIDs)
                    else { return false }
                    return matchesAlias(candidate)
                }.map(\.id))
            return choose(matches)
        }

        let exact = Set(
            compatible.filter { candidate in
                !name.isEmpty && (nameKey(candidate.name) == name || matchesAlias(candidate))
            }.map(\.id))
        if let value = occurrence.address, let key = addressKey(value), occurrence.kind == .person {
            var addressMatches: Set<String> = []
            var confirmed: Set<String> = []
            for candidate in compatible {
                for address in candidate.addresses where addressKey(address.value) == key {
                    let inScope = address.scope != nil && address.scope == occurrence.scope
                    guard inScope || (address.confirmed && address.scope == nil) else { continue }
                    addressMatches.insert(candidate.id)
                    if address.confirmed { confirmed.insert(candidate.id) }
                }
            }
            if !addressMatches.isEmpty {
                let corroborated = addressMatches.intersection(exact)
                if addressMatches.count > 1 || (!exact.isEmpty && corroborated.isEmpty) {
                    return .unresolved(addressMatches.union(exact).sorted())
                }
                // An unconfirmed address cannot break a tie on the strength of ASR text alone.
                if !confirmed.isEmpty || (occurrence.form != .asr && !corroborated.isEmpty) {
                    return choose(addressMatches)
                }
            }
        }
        if occurrence.form == .asr {
            // The recognizer can emit one person's exact spelling for another person's name.
            // Keep exact candidates even when the review-only alternatives reach their cap.
            let alternatives = fuzzyMatches(name, in: compatible, excluding: exact)
            if !alternatives.isEmpty { return .unresolved(exact.union(alternatives).sorted()) }
        }
        return choose(exact)
    }

    // Compare literal mailbox bytes (including local-part case, dots and plus tags).
    // Fold only ASCII DNS case; no provider rules or IDNA rewriting.
    private static func addressKey(_ address: String) -> [UInt8]? {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
            !address.contains(where: \.isWhitespace)
        else { return nil }
        return Array(parts[0].utf8) + [64] + parts[1].utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }
    }

    private static func fuzzyMatches(_ name: String, in candidates: [Candidate], excluding exact: Set<String>)
        -> [String]
    {
        let source = fuzzyWords(name)
        guard !source.isEmpty else { return [] }
        let sourceCharacters = Array(source.joined(separator: " "))
        let sourcePhonetics = source.map(phoneticKey)
        var hits: [String] = []
        for candidate in candidates {
            if exact.contains(candidate.id) || hits.contains(candidate.id)
                || (hits.count == fuzzyLimit && candidate.id > hits[fuzzyLimit - 1])
            {
                continue
            }
            let target = fuzzyWords(nameKey(candidate.name))
            guard !target.isEmpty, source.count == target.count else { continue }
            let close =
                sourceCharacters.count >= 5
                && withinOneEdit(sourceCharacters, Array(target.joined(separator: " ")))
            let soundsLike = zip(sourcePhonetics, target).allSatisfy { key, word in
                key != nil && key == phoneticKey(word)
            }
            if close || soundsLike {
                hits.append(candidate.id)
                hits.sort()
                if hits.count > fuzzyLimit { hits.removeLast() }
            }
        }
        return hits
    }

    private static func fuzzyWords(_ name: String) -> ArraySlice<Substring> {
        guard name.utf8.prefix(129).count <= 128 else { return [] }
        let words = name.split(separator: " ")
        if let first = words.first, honorifics.contains(first.last == "." ? first.dropLast() : first) {
            return words.dropFirst()
        }
        return words[...]
    }

    private static func withinOneEdit(_ left: [Character], _ right: [Character]) -> Bool {
        guard abs(left.count - right.count) <= 1 else { return false }
        let (shorter, longer) = left.count <= right.count ? (left, right) : (right, left)
        var i = 0
        var j = 0
        var edited = false
        while i < shorter.count {
            if shorter[i] != longer[j] {
                if edited { return false }
                edited = true
                if shorter.count != longer.count {
                    j += 1
                    continue
                }
            }
            i += 1
            j += 1
        }
        return true
    }

    // A small English phonetic key for suggestions only. Keep other scripts literal.
    private static func phoneticKey(_ word: Substring) -> [UInt8]? {
        let letters = word.utf8
        guard let initial = letters.first, letters.allSatisfy({ (97...122).contains($0) }) else { return nil }
        func code(_ byte: UInt8) -> UInt8 {
            switch byte {
            case 98, 102, 112, 118: 1  // b, f, p, v
            case 99, 103, 106, 107, 113, 115, 120, 122: 2  // c, g, j, k, q, s, x, z
            case 100, 116: 3  // d, t
            case 108: 4  // l
            case 109, 110: 5  // m, n
            case 114: 6  // r
            default: 0
            }
        }
        var result = [initial]
        var previous = code(initial)
        for letter in letters.dropFirst() where letter != 104 && letter != 119 {  // h, w
            let next = code(letter)
            if next != 0 && next != previous { result.append(next) }
            previous = next
        }
        return result
    }
}
