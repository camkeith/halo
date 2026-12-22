import AppKit
import CoreText
import Foundation
import HaloCore
import Testing

@testable import HaloUI

/// Audit round 5 (run): a refused name with a kept direction mark must not turn its reason line around. Kept from
/// the audit.
@Suite struct AuditSpeakerSheetRound5Tests {
    /// The characters of `text` in the order a line draws them, left to right, without format characters.
    private func drawn(_ text: String) -> String {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)]))
        let ns = text as NSString
        var placed: [(CGFloat, String)] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var indexes = [CFIndex](repeating: 0, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indexes)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for index in 0..<count {
                let character = ns.substring(with: NSRange(location: indexes[index], length: 1))
                if character.unicodeScalars.first?.properties.generalCategory != .format {
                    placed.append((positions[index].x, character))
                }
            }
        }
        return placed.sorted { $0.0 < $1.0 }.map(\.1).joined()
    }

    /// "‏Me" (a right-to-left mark, then Me) is refused; its reason must still read left to right.
    @Test(arguments: ["\u{200F}Me", "\u{061C}Others", "\u{200F}Speaker 2"])
    func aReasonWithAMarkReadsInOrder(_ typed: String) throws {
        let reason = try #require(MeetingSpeakersSheetState.problem(typed))
        #expect(drawn(reason).hasSuffix("Type another name."), "\(drawn(reason))")
    }
}
