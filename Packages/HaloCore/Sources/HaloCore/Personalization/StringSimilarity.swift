import Foundation

/// The similarity measures the snap pass scores fuzzy matches with (add-personalization D5). They follow the rules of
/// the research prototype's library (jellyfish 1.x), so the measured thresholds carry over; no code is copied.
public enum StringSimilarity {
    /// `1 - distance / max(length)` with the Levenshtein distance over characters; 0 when either input is empty.
    public static func levenshteinRatio(_ first: String, _ second: String) -> Double {
        let a = Array(first)
        let b = Array(second)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(previous[j] + 1, current[j - 1] + 1, substitution)
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[b.count]) / Double(max(a.count, b.count))
    }

    /// Jaro-Winkler similarity: the prefix boost (up to 4 characters, scale 0.1) applies when the Jaro similarity
    /// is above 0.7. 0 when either input is empty or nothing matches.
    public static func jaroWinkler(_ first: String, _ second: String) -> Double {
        let a = Array(first)
        let b = Array(second)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let range = max(0, max(a.count, b.count) / 2 - 1)
        var aMatched = [Bool](repeating: false, count: a.count)
        var bMatched = [Bool](repeating: false, count: b.count)
        var common = 0
        for i in a.indices {
            let low = max(0, i - range)
            let high = min(i + range, b.count - 1)
            guard low <= high else { continue }
            for j in low...high where !bMatched[j] && b[j] == a[i] {
                aMatched[i] = true
                bMatched[j] = true
                common += 1
                break
            }
        }
        guard common > 0 else { return 0 }
        var k = 0
        var transpositions = 0
        for i in a.indices where aMatched[i] {
            while !bMatched[k] { k += 1 }
            if a[i] != b[k] { transpositions += 1 }
            k += 1
        }
        let m = Double(common)
        var weight = (m / Double(a.count) + m / Double(b.count) + (m - Double(transpositions / 2)) / m) / 3
        if weight > 0.7 {
            var prefix = 0
            while prefix < min(4, a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
            weight += Double(prefix) * 0.1 * (1 - weight)
        }
        return weight
    }

    /// The original Metaphone key (Lawrence Philips, 1990), uppercase, with the rules as jellyfish 1.x applies them
    /// (so "TH" is `0` and "Thompson" is `0MPSN`; a final "MB" and "GN" drop the silent letters). Letters are folded to `a` to `z` first; other characters are
    /// ignored except spaces, which separate words.
    public static func metaphone(_ word: String) -> String {
        var s: [Character] = []
        for scalar in word.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars {
            if ("a"..."z").contains(scalar) || scalar == " " { s.append(Character(scalar)) }
        }
        if s.count >= 2, ["kn", "gn", "pn", "wr", "ae"].contains(String(s[0...1])) { s.removeFirst() }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        var out = ""
        var i = 0
        while i < s.count {
            let c = s[i]
            let next: Character? = i + 1 < s.count ? s[i + 1] : nil
            let after: Character? = i + 2 < s.count ? s[i + 2] : nil
            let previous: Character? = i > 0 ? s[i - 1] : nil
            if c == next, c != "c" {
                i += 1
                continue
            }
            switch c {
            case "a", "e", "i", "o", "u":
                if i == 0 || previous == " " { out.append(c) }
            case "b":
                if !(previous == "m" && next == nil) { out += "b" }
            case "c":
                if (next == "i" && after == "a") || next == "h" {
                    out += "x"
                    i += 1
                } else if let next, "iey".contains(next) {
                    out += "s"
                    i += 1
                } else {
                    out += "k"
                }
            case "d":
                if next == "g", let after, "iey".contains(after) {
                    out += "j"
                    i += 2
                } else {
                    out += "t"
                }
            case "f", "j", "l", "m", "n", "r":
                out.append(c)
            case "g":
                if let next, "iey".contains(next) {
                    out += "j"
                } else if next == "h", !(after.map(vowels.contains) ?? false) {
                    i += 1
                } else if next == "n", after == nil {
                    i += 1
                } else {
                    out += "k"
                }
            case "h":
                if i == 0 || (next.map(vowels.contains) ?? false) || !(previous.map(vowels.contains) ?? false) {
                    out += "h"
                }
            case "k":
                if previous != "c" { out += "k" }
            case "p":
                if next == "h" {
                    out += "f"
                    i += 1
                } else {
                    out += "p"
                }
            case "q":
                out += "k"
            case "s":
                if next == "h" {
                    out += "x"
                    i += 1
                } else if next == "i", after == "o" || after == "a" {
                    out += "x"
                    i += 2
                } else {
                    out += "s"
                }
            case "t":
                if next == "i", after == "o" || after == "a" {
                    out += "x"
                } else if next == "h" {
                    out += "0"
                    i += 1
                } else if next != "c" || after != "h" {
                    out += "t"
                }
            case "v":
                out += "f"
            case "w":
                if i == 0, next == "h" {
                    i += 1
                    out += "w"
                } else if next.map(vowels.contains) ?? false {
                    out += "w"
                }
            case "x":
                if i == 0 {
                    out += next == "h" || (next == "i" && (after == "o" || after == "a")) ? "x" : "s"
                } else {
                    out += "ks"
                }
            case "y":
                if next.map(vowels.contains) ?? false { out += "y" }
            case "z":
                out += "s"
            case " ":
                if !out.isEmpty, out.last != " " { out += " " }
            default:
                break
            }
            i += 1
        }
        return out.uppercased()
    }
}
