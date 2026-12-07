import Foundation
import HaloNotes
import Testing

/// Checks that an edit changed only its own bytes (design D3): every stretch of the
/// original outside the replaced ranges appears unchanged, in order, outside the
/// changed ranges of the result, and applying the replacements to the original
/// gives the result.
func expectOnlyChanged(
    _ before: String, _ change: TextChange, sourceLocation: SourceLocation = #_sourceLocation
) {
    let old = before as NSString
    let new = change.text as NSString
    var oldCursor = 0
    var newCursor = 0
    var rebuilt = ""
    for replacement in change.replacements {
        let keptOld = NSRange(location: oldCursor, length: replacement.original.location - oldCursor)
        let keptNew = NSRange(location: newCursor, length: replacement.updated.location - newCursor)
        #expect(keptOld.length >= 0 && keptNew.length >= 0, sourceLocation: sourceLocation)
        guard keptOld.length >= 0, keptNew.length >= 0 else { return }
        #expect(
            Array(old.substring(with: keptOld).utf16) == Array(new.substring(with: keptNew).utf16),
            sourceLocation: sourceLocation)
        rebuilt += old.substring(with: keptOld) + new.substring(with: replacement.updated)
        oldCursor = NSMaxRange(replacement.original)
        newCursor = NSMaxRange(replacement.updated)
    }
    #expect(old.length - oldCursor == new.length - newCursor, sourceLocation: sourceLocation)
    #expect(
        Array(old.substring(from: oldCursor).utf16) == Array(new.substring(from: newCursor).utf16),
        sourceLocation: sourceLocation)
    rebuilt += old.substring(from: oldCursor)
    #expect(Array(rebuilt.utf8) == Array(change.text.utf8), sourceLocation: sourceLocation)
}
