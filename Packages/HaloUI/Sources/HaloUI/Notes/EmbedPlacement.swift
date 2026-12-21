import AppKit
import HaloNotes

/// Where a file chosen from Image or PDF… goes (add-notes-live-editing D2 "Image or PDF… from a menu"). The file is
/// stored after an `await`, so the place is followed through every edit from the moment the file panel opens, a
/// Halo write through `reload(_:runs:)` and a dictation included, and the embed is written where the place is then.
/// Only an edit whose changed range runs past the point removes it: an edit of several ranges (Return renumbering a
/// list) is followed range by range. A paste's place is followed the same way (`followedPoint(at:)`).
@MainActor public final class EmbedPlacement {
    public let placement: ComponentPlacement
    /// The offset the embed goes from: the caret (the selection's end), the end of the "+"'s block's last line, or
    /// the `/query`'s start. Nil once an edit removed it.
    public private(set) var point: Int?
    /// The `/query` while its text is as typed; nil once an edit touched it.
    private(set) var query: NSRange?
    /// The selection when the file panel opened, followed through the edits since.
    private(set) var choiceSelection: NSRange
    /// For the "+": text inserted exactly at the point stays in that block, so the point stays in front of it.
    private let keepsInsertionAtPoint: Bool
    private var observer: (any NSObjectProtocol)?
    private weak var storage: NSTextStorage?
    private weak var view: HaloTextView?

    init(placement: ComponentPlacement, point: Int, selection: NSRange, view: HaloTextView) {
        self.placement = placement
        self.point = point
        self.choiceSelection = selection
        if case .replacing(let range) = placement { query = range }
        if case .after = placement { keepsInsertionAtPoint = true } else { keepsInsertionAtPoint = false }
        self.view = view
        self.storage = view.textStorage
        guard let storage else { return }
        observer = NotificationCenter.default.addObserver(
            // Before processing, while `editedRange` is still only the replaced characters: fixing attributes
            // widens it to whole paragraphs.
            forName: NSTextStorage.willProcessEditingNotification, object: storage, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let storage = self.storage, storage.editedMask.contains(.editedCharacters) else {
                    return
                }
                if let steps = self.view?.editSteps {
                    for step in steps { self.track(step.range, delta: step.delta) }
                    return
                }
                let edited = storage.editedRange
                let delta = storage.changeInLength
                self.track(NSRange(location: edited.location, length: edited.length - delta), delta: delta)
            }
        }
    }

    /// Follows one edit: `old` is the replaced range in the text before it, `delta` the change in length.
    func track(_ old: NSRange, delta: Int) {
        let end = NSMaxRange(old)
        if let at = point, old.location <= at {
            if end > at {
                point = nil
            } else if !(keepsInsertionAtPoint && old.length == 0 && old.location == at) {
                point = at + delta
            }
        }
        if let range = query {
            let touches =
                old.length == 0
                ? old.location > range.location && old.location <= NSMaxRange(range)
                : end > range.location && old.location < NSMaxRange(range)
            if touches {
                query = nil
            } else if old.length == 0 ? old.location <= range.location : end <= range.location {
                query = NSRange(location: range.location + delta, length: range.length)
            }
        }
        // Text inserted at the caret is the person typing there, so it no longer counts as where the choice left it.
        if !(old.length == 0 && old.location == choiceSelection.location && choiceSelection.length == 0) {
            choiceSelection = HaloTextView.shifted(choiceSelection, past: old, delta: delta)
        }
    }

    /// Stops following edits: the file was written, refused or the panel cancelled.
    public func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

extension HaloTextView {
    /// The place a file chosen now for `placement` goes, followed from now on (design D2). The surface creates it
    /// when it opens the file panel.
    public func embedPlacement(for placement: ComponentPlacement) -> EmbedPlacement {
        let text = string as NSString
        let selection = selectedRange()
        let point: Int
        switch placement {
        case .atCaret:
            var end = NSMaxRange(selection)
            // A selection that ends at a line's start does not touch that line.
            if selection.length > 0, end > 0, end <= text.length, text.character(at: end - 1) == 0x0A { end -= 1 }
            point = end
        case .after(let block):
            // The "+"'s block ends at its last line's end, before the line break.
            point = NSMaxRange(block)
        case .replacing(let query):
            point = query.location
        }
        return EmbedPlacement(placement: placement, point: point, selection: selection, view: self)
    }

    /// `offset` followed through every edit as a chosen file's place is: a pasted file's place, written inline there
    /// once the file is stored, and removed by an edit that runs past it.
    public func followedPoint(at offset: Int) -> EmbedPlacement {
        EmbedPlacement(placement: .atCaret, point: offset, selection: selectedRange(), view: self)
    }

    /// Writes a stored file's `![[name]]` where `placement` now is, as one Undo "Insert Image or PDF" (design D2):
    /// where any block component from that point goes, after front matter, a code block or a table that came to
    /// hold it, and in place of an unchanged `/query` otherwise. The embed keeps its third-party run. The caret
    /// moves to the embed's empty line only when the selection is still where the choice left it. Returns false,
    /// changing nothing, when an edit removed the place.
    @discardableResult
    public func writeEmbed(name: String, isPDF: Bool, at placement: EmbedPlacement) -> Bool {
        placement.stop()
        let text = string
        guard let point = placement.point, point <= (text as NSString).length else { return false }
        let embed = "![[\(name)]]"
        let caret = NSRange(location: point, length: 0)
        let edit: BlockEdits.Edit =
            if let query = placement.query, BlockEdits.region(in: text, selection: caret) == .body {
                BlockEdits.insert(.embed(embed), in: text, replacingQuery: query)
            } else {
                BlockEdits.insert(.embed(embed), in: text, selection: caret)
            }
        let edits = edit.replacements.map { replacement -> (range: NSRange, text: String, runs: [EditorTaintRun]) in
            let found = (replacement.text as NSString).range(of: embed)
            let runs =
                found.location == NSNotFound
                ? [] : [EditorTaintRun(start: found.location, end: NSMaxRange(found), label: .thirdParty)]
            return (replacement.range, replacement.text, runs)
        }
        let current = selectedRange()
        let moves = current == placement.choiceSelection
        let selection = moves ? edit.selection : Self.mapped(current, through: edit.replacements)
        guard replace(edits, selecting: selection, actionName: "Insert Image or PDF") else { return false }
        if moves { scrollRangeToVisible(edit.selection) }
        announce(isPDF ? "PDF inserted" : "Image inserted")
        return true
    }

    /// `range` after `replacements` (ranges in the text before them, not overlapping).
    static func mapped(_ range: NSRange, through replacements: [(range: NSRange, text: String)]) -> NSRange {
        replacements.sorted { $0.range.location > $1.range.location }.reduce(range) { range, replacement in
            shifted(
                range, past: replacement.range, delta: (replacement.text as NSString).length - replacement.range.length)
        }
    }
}
