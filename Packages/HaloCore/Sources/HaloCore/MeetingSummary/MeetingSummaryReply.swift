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

    /// The 1-based numbers of the notes a review called wrong.
    static func rejectedNotes(_ text: String) -> Set<Int> {
        Set(text.matches(of: /"note"\s*:\s*(\d+)\s*,\s*"ok"\s*:\s*false/).compactMap { Int($0.1) })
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
        let refs = (object["refs"] as? [Any])?.compactMap { value -> Int? in
            if let number = value as? Int { return number }
            return (value as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))) }
        }.filter { $0 > 0 }
        let heading = kind == .topic ? string(object["heading"]) : nil
        guard kind != .topic || heading != nil else { return nil }
        return Line(
            kind: kind, text: text, refs: refs ?? [], heading: heading,
            owner: kind == .action ? string(object["owner"]) : nil, due: kind == .action ? string(object["due"]) : nil)
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
            text.lowercased() != "null"
        else { return nil }
        return text
    }
}
