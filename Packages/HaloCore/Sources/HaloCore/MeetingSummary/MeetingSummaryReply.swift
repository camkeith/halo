import Foundation

/// The model's JSON before any of it is believed. Refs are 1-based line numbers of one prompt.
struct MeetingSummaryReply: Equatable {
    struct Line: Equatable {
        var text: String
        var refs: [Int]
    }

    struct Topic: Equatable {
        var heading: String
        var lines: [Line]
    }

    struct Action: Equatable {
        var line: Line
        var owner: String?
        var due: String?
    }

    var overview: [Line] = []
    var topics: [Topic] = []
    var decisions: [Line] = []
    var actions: [Action] = []

    /// Nil unless the text holds one JSON object with at least one of the known lists. A code fence or a stray word
    /// around it is tolerated; a malformed entry is skipped, because the rest of the reply is still checked line by line.
    init?(_ text: String) {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
            let object = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any],
            ["overview", "topics", "decisions", "actions"].contains(where: { object[$0] is [Any] })
        else { return nil }
        func entries(_ value: Any?) -> [[String: Any]] { (value as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] }
        overview = entries(object["overview"]).compactMap { Self.line($0, key: "text") }
        topics = entries(object["topics"]).compactMap { topic in
            guard let heading = Self.string(topic["heading"]) else { return nil }
            return Topic(heading: heading, lines: entries(topic["lines"]).compactMap { Self.line($0, key: "text") })
        }
        decisions = entries(object["decisions"]).compactMap { Self.line($0, key: "text") }
        actions = entries(object["actions"]).compactMap { action in
            Self.line(action, key: "task").map {
                Action(line: $0, owner: Self.string(action["owner"]), due: Self.string(action["due"]))
            }
        }
    }

    private static func line(_ object: [String: Any], key: String) -> Line? {
        guard let text = string(object[key]) else { return nil }
        let refs = (object["refs"] as? [Any])?.compactMap { value -> Int? in
            if let number = value as? Int { return number }
            return (value as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))) }
        }
        return Line(text: text, refs: refs ?? [])
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
            text.lowercased() != "null"
        else { return nil }
        return text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}
