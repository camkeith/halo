import Foundation

@testable import HaloCore

extension CommandJob {
    /// A job whose `pasted` parts of `source` came from outside, as a paste from the web or an email would (tests):
    /// the first occurrence of each part.
    init(kind: Kind, source: String, instruction: String, pasted: [String]) {
        let text = source as NSString
        self.init(
            kind: kind, source: source, instruction: instruction,
            outside: pasted.map { part in
                let range = text.range(of: part)
                precondition(range.location != NSNotFound, "\(part) is not in the source")
                return range.location..<NSMaxRange(range)
            })
    }
}
