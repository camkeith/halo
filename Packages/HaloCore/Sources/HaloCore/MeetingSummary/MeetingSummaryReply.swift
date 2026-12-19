import Foundation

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
    }

    var lines: [Line]

    /// Nil without one readable line. Code fences, stray words and broken lines are skipped.
    init?(_ text: String) {
        lines = text.split(whereSeparator: \.isNewline).compactMap { Self.line($0) }
        if lines.isEmpty { return nil }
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
