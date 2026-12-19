import Foundation
import NaturalLanguage

/// The model's reply before any of it is believed: one small JSON object per line. Small models lose a bracket in
/// deeply nested JSON and with it the whole reply; here a broken line costs only itself. Refs are 1-based line
/// numbers of one prompt.
struct MeetingSummaryReply: Equatable {
    struct Line: Equatable {
        var kind: MeetingSummaryLineKind
        var text: String
        var refs: [Int]
        var heading: String? = nil
        var owner: String? = nil
        var due: String? = nil
        /// Set when an opening was cut into its sentences.
        var part: MeetingSummaryPart? = nil

        private static let pointers: Set<String> = [
            "it", "its", "they", "their", "them", "this", "that", "these", "those", "he", "his", "she", "her", "both",
            "and", "but", "so", "also", "then", "however", "otherwise", "instead", "except", "only", "unless",
            "although", "though", "still", "yet", "not", "apart", "besides",
        ]
        /// "Everyone gets the raise in April. Except the interns."
        private static let limits: Set<String> = [
            "except", "only", "unless", "until", "if", "but", "however", "instead", "then", "although", "though",
            "without", "no", "not", "cannot", "never", "none", "nobody", "nothing",
        ]
        private static let abbreviations: Set<String> = ["prof", "corp", "sept", "dept", "approx", "vs"]

        /// "It costs more", "Jon cancelled them", "The cafe is closed that day", but not "There are two roles".
        private static func pointsBack(_ sentence: String) -> Bool {
            let text = sentence.lowercased()
            return pointers.contains(String(text.prefix { $0.isLetter }))
                || text.contains(/\b(them|after that|until then|for now|in fact|actually)\b/)
                || text.contains(/\b(that|same) (day|night|week|weekend|month|quarter|year|time)\b/)
                || text.contains(/. there\b|^there\b(?!['’]| (is|are|was|were|has|have|will|may|might)\b)/)
                || !hasVerb(sentence)
        }

        /// "Mostly in Ohio." has none. The tagger misses a few ("The beta ships in May"), which only ties a true sentence
        /// to the one before it.
        private static func hasVerb(_ text: String) -> Bool {
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = text
            tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
            return tagger.tags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass)
                .contains { $0.0 == .verb }
        }

        private static func limits(_ text: String) -> Bool {
            text.lowercased().replacing("’", with: "'").split { !$0.isLetter && $0 != "'" }
                .contains { limits.contains(String($0)) || $0.hasSuffix("n't") }
        }

        /// The sentences of an opening, each with all of its line numbers: one weak sentence costs only itself. A
        /// doubtful sentence end ("Dr.", "a.m.") is none. Which words point back is known for English only, so other
        /// languages are not cut. A line that cites more than three lines for each sentence shows nothing for any of
        /// them and stays whole.
        func sentences(isEnglish: Bool) -> [Line] {
            guard kind == .overview, isEnglish else { return [self] }
            var texts: [String] = []
            var isOpen = false
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { part, _, _, _ in
                guard let part = part?.trimmingCharacters(in: .whitespaces), !part.isEmpty else { return }
                if isOpen { texts[texts.count - 1] += " " + part } else { texts.append(part) }
                let last = part.split(separator: " ").last?.trimmingCharacters(in: .punctuationCharacters) ?? ""
                isOpen =
                    last.contains { $0 == "." && !last.contains(where: \.isNumber) }
                    || (last.count <= 3 && last.first?.isUppercase == true)
                    || Self.abbreviations.contains(last.lowercased())
            }
            guard texts.count > 1, refs.count <= 3 * texts.count else { return [self] }
            let things = texts.map { text in
                MeetingSummaryWords.content(text).subtracting(
                    MeetingSummaryWords.names(text).compactMap(MeetingSummaryWords.stem)
                ).filter { !$0.allSatisfy(\.isNumber) }
            }
            return texts.indices.map { index in
                var line = self
                line.text = texts[index]
                line.part = MeetingSummaryPart()
                if index > 0, Self.pointsBack(texts[index]) { line.part?.after = texts[index - 1] }
                guard index + 1 < texts.count else { return line }
                let next = texts[index + 1]
                // "Three adults are coming. Dana joins as the fourth adult." Only three sentences are shown, so a
                // fourth on the same subject costs nothing.
                let goesOn =
                    index + 1 < MeetingSummaryCheck.maximumOverviews
                    && !things[index].isDisjoint(with: things[index + 1])
                if goesOn || Self.pointsBack(next) || Self.limits(next) { line.part?.before = next }
                return line
            }
        }
    }

    var lines: [Line]

    /// Nil without one readable line. Code fences, stray words and broken lines are skipped.
    init?(_ text: String) {
        lines = Self.objects(in: text).compactMap { Self.line($0) }
        if lines.isEmpty { return nil }
    }

    /// One piece of the reply for each object. Now and then a model writes several on one line. Inside a text a quote
    /// is always escaped, so `{"key":` can only begin an object.
    static func objects(in text: String) -> [Substring] {
        text.split(whereSeparator: \.isNewline).flatMap { raw in
            let starts = raw.ranges(of: /\{\s*"\w+"\s*:/).map(\.lowerBound)
            guard starts.count > 1, object(raw) == nil else { return [raw] }
            return zip(starts, starts.dropFirst() + [raw.endIndex]).map { raw[$0..<$1] }
        }
    }

    /// What a review said of each note, by its 1-based number. Two answers about one note count as wrong.
    static func verdicts(_ text: String) -> [Int: Bool] {
        var result: [Int: Bool] = [:]
        for match in text.matches(of: /\{[^{}]*\}/) {
            guard let object = object(match.output), let note = number(object["note"]) else { continue }
            let ok: Bool? =
                switch object["ok"] {
                case let value as Bool: value
                case let value as String: ["true": true, "false": false][value.lowercased()]
                default: nil
                }
            if let ok { result[note] = ok && result[note] != false }
        }
        return result
    }

    private static func number(_ value: Any?) -> Int? {
        value as? Int
            ?? (value as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))) }
    }

    private static func object(_ raw: Substring) -> [String: Any]? {
        guard let open = raw.firstIndex(of: "{"), let close = raw.lastIndex(of: "}"), open < close else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(raw[open...close].utf8)) as? [String: Any]
    }

    private static func line(_ raw: Substring) -> Line? {
        guard let object = object(raw),
            let kind = string(object["kind"]).flatMap({ MeetingSummaryLineKind(rawValue: $0.lowercased()) }),
            let text = string(object["text"])
        else { return nil }
        let refs = (object["refs"] as? [Any])?.compactMap(number).filter { $0 > 0 }
        let heading = kind == .topic ? string(object["heading"]) : nil
        guard kind != .topic || heading != nil else { return nil }
        return Line(
            kind: kind, text: text, refs: refs ?? [], heading: heading,
            owner: kind == .action ? string(object["owner"]) : nil, due: kind == .action ? string(object["due"]) : nil)
    }

    /// Without control characters and marks that turn the direction of text: they hide words, and the store refuses a
    /// text that starts with a null character.
    private static func string(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let visible = raw.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { return " " }
            switch scalar.value {
            case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF: return nil
            default: return CharacterSet.controlCharacters.contains(scalar) && scalar.value < 0xA0 ? nil : scalar
            }
        }
        let text = String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty,
            text.lowercased() != "null"
        else { return nil }
        return text
    }
}
