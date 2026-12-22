/// Deterministic signals for common script changes and some same-script language changes.
/// Mixed, short or unrecognized text is often inconclusive and is still subject to review.
enum CommandLanguageShift {
    static func detectsChange(_ original: String, _ proposed: String) -> Bool {
        if let before = dominantScript(original), let after = dominantScript(proposed), before != after { return true }
        if let before = language(original), let after = language(proposed), before != after { return true }
        return false
    }

    private enum Script { case latin, cyrillic, greek, eastAsian, arabic, hebrew, devanagari, other }

    private static func dominantScript(_ text: String) -> Script? {
        var counts: [Script: Int] = [:]
        for scalar in text.unicodeScalars {
            guard scalar.properties.isAlphabetic else { continue }
            let script: Script
            switch scalar.value {
            case 0x0041...0x007A, 0x00C0...0x024F, 0x1E00...0x1EFF: script = .latin
            case 0x0400...0x052F: script = .cyrillic
            case 0x0370...0x03FF, 0x1F00...0x1FFF: script = .greek
            case 0x3040...0x30FF, 0x3400...0x9FFF, 0xAC00...0xD7AF, 0x20000...0x323AF: script = .eastAsian
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF: script = .arabic
            case 0x0590...0x05FF: script = .hebrew
            case 0x0900...0x097F: script = .devanagari
            default: script = .other
            }
            counts[script, default: 0] += 1
        }
        let total = counts.values.reduce(0, +)
        guard let winner = counts.first(where: { $0.key != .other && $0.value >= 3 && $0.value > total / 2 }) else {
            return nil
        }
        return winner.key
    }

    private static let cues: [Set<String>] = [
        ["the", "and", "with", "you", "have", "this", "that", "for", "from", "your"],
        ["les", "avec", "vous", "avez", "pour", "dans", "nous", "voici", "des", "est"],
        ["los", "las", "con", "usted", "para", "una", "del", "está", "tiene", "también"],
        ["der", "die", "das", "und", "mit", "ist", "für", "nicht", "auch", "wir"],
        ["uma", "com", "você", "não", "também", "são", "dos", "das", "tem", "isso"],
        ["gli", "della", "delle", "sono", "anche", "dell", "abbiamo", "questo", "quella", "non"],
        ["het", "een", "van", "voor", "niet", "zijn", "hebben", "naar", "ook", "deze"],
    ]

    private static func language(_ text: String) -> Int? {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        let scores = cues.map { $0.intersection(words).count }
        guard let best = scores.max(), best >= 3, scores.filter({ $0 >= best - 1 }).count == 1 else { return nil }
        return scores.firstIndex(of: best)
    }
}
