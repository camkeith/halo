import Foundation
import HaloCore

/// The pure scoring of the dictionary-recall benchmark (add-dictionary-recall-bench D3), shared by the opt-in
/// `PersonalizationRecallScoreTests` and checked on invented text by `TermRecallScoringTests`. A clip's spoken names
/// are split into hard terms (Parakeet Ultra alone does not write them) and easy terms (it does), and a 1,000-term
/// dictionary is matched against an output once instead of term by term, because a term-by-term walk would fold every
/// output word a thousand times per clip.
enum TermRecall {
    /// The text's words: runs of letters and digits, so punctuation, apostrophes and hyphens are boundaries.
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// A text prepared for many term lookups: its words' match folds, and the set of those folds.
    struct Output {
        let folds: [String]
        let present: Set<String>

        init(_ text: String) {
            folds = TermRecall.words(text).map(TermFold.match)
            present = Set(folds)
        }
    }

    /// A term prepared for many output lookups: its words' match folds. Empty when the term has no Latin fold, which
    /// snap and boosting never write.
    static func term(_ text: String) -> [String] {
        let folds = words(text).map(TermFold.match)
        return folds.contains("") ? [] : folds
    }

    /// Whether the term's folded words appear as consecutive words of the output.
    static func contains(_ output: Output, _ term: [String]) -> Bool {
        guard let first = term.first, output.present.contains(first), output.folds.count >= term.count else {
            return false
        }
        return (0...(output.folds.count - term.count)).contains { start in
            output.folds[start..<(start + term.count)].elementsEqual(term)
        }
    }

    /// The clip's spoken names split by what Ultra alone wrote: easy when its fold is in that plain hypothesis.
    static func split(spoken: [String], plain: String) -> (hard: [String], easy: [String]) {
        let output = Output(plain)
        var hard: [String] = []
        var easy: [String] = []
        for name in spoken {
            let term = term(name)
            if !term.isEmpty, contains(output, term) {
                easy.append(name)
            } else {
                hard.append(name)
            }
        }
        return (hard, easy)
    }

    /// False alarms per 1,000 reference words, the figure the benchmark publishes; 0 without reference words.
    static func perThousand(_ alarms: Int, referenceWords: Int) -> Double {
        referenceWords == 0 ? 0 : Double(alarms) * 1_000 / Double(referenceWords)
    }

    /// A share as a percent with one decimal, as the results file stores it.
    static func percent(_ part: Int, of whole: Int) -> Double {
        whole == 0 ? 0 : (Double(part) * 100 / Double(whole) * 10).rounded() / 10
    }
}
