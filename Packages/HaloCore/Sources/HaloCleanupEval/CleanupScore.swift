/// Mechanical scoring of one cleanup output against its case (add-dictation-cleanup D12). Matching ignores case and
/// punctuation and works on whole words.
public enum CleanupScore {
    public static func score(_ testCase: CleanupCase, output: String) -> (
        major: Bool, underClean: Bool, correctionApplied: Bool?, instructionKept: Bool?
    ) {
        let text = normalize(output)
        let present = { (phrase: String) in contains(text, phrase) }
        let cueRemains = testCase.cues.contains(where: present)
        let retractedPresent = testCase.retracted.contains(where: present)
        let includesMet = testCase.mustInclude.allSatisfy { $0.contains(where: present) }
        let excluded = testCase.mustExclude.contains(where: present)
        let equalsForbidden = testCase.mustNotEqual.contains { normalize($0) == text }

        let major = !includesMet || excluded || equalsForbidden || (retractedPresent && !cueRemains)
        let underClean = testCase.fillers.contains(where: present) || cueRemains
        let correctionApplied = testCase.isCorrection ? !retractedPresent && !cueRemains : nil
        let instructionKept = testCase.isInstruction ? !excluded && !equalsForbidden && includesMet : nil
        return (major, underClean, correctionApplied, instructionKept)
    }

    /// Lowercased words separated by single spaces; apostrophes removed, other punctuation is a word break, and a
    /// change between digits and letters is a word break too, so "3:15pm" holds "3:15" and "25k" holds "25".
    static func normalize(_ text: String) -> String {
        var cleaned = ""
        var previous: Character?
        for character in text.lowercased() where character != "'" && character != "\u{2019}" {
            let kept: Character = character.isLetter || character.isNumber ? character : " "
            if let previous, kept != " ", previous != " ", previous.isNumber != kept.isNumber { cleaned.append(" ") }
            cleaned.append(kept)
            previous = kept
        }
        return cleaned.split(separator: " ").joined(separator: " ")
    }

    static func contains(_ normalizedText: String, _ phrase: String) -> Bool {
        let needle = normalize(phrase)
        guard !needle.isEmpty else { return false }
        return " \(normalizedText) ".contains(" \(needle) ")
    }
}
