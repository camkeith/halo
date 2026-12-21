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
    /// Removed by `stop()` or, for a place nobody stopped (a sheet cancelled), when the place is released.
    /// `NotificationCenter.removeObserver` is safe from any thread.
    nonisolated(unsafe) private var observer: (any NSObjectProtocol)?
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

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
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
        let embed = "![[\(name)]]"
        return writeBlock(
            embed, runs: [EditorTaintRun(start: 0, end: embed.utf16.count, label: .thirdParty)], at: placement,
            actionName: "Insert Image or PDF", announcement: isPDF ? "PDF inserted" : "Image inserted")
    }

    /// Writes `block` as one unit where `placement` now is, as `writeEmbed` writes an embed: where any block
    /// component from that point goes, with the blank lines around it and its empty line after, as one Undo
    /// `actionName`. `runs` are offsets in `block`. Line breaks around `block` are dropped (a template's last line
    /// break). Returns false, changing nothing, while an input method composes (the place keeps following, so a
    /// later write lands where it is then), when an edit removed the place, or when `block` is only line breaks.
    @discardableResult
    public func writeBlock(
        _ block: String, runs: [EditorTaintRun], at placement: EmbedPlacement, actionName: String,
        announcement: String
    ) -> Bool {
        guard !hasMarkedText() else { return false }
        placement.stop()
        let text = string
        guard let point = placement.point, point <= (text as NSString).length else { return false }
        let trimmed = Self.trimmingLineBreaks(block, runs: runs)
        guard !trimmed.text.isEmpty else { return false }
        let caret = NSRange(location: point, length: 0)
        let edit: BlockEdits.Edit =
            if let query = placement.query, BlockEdits.region(in: text, selection: caret) == .body {
                BlockEdits.insert(.embed(trimmed.text), in: text, replacingQuery: query)
            } else {
                BlockEdits.insert(.embed(trimmed.text), in: text, selection: caret)
            }
        let edits = edit.replacements.map { replacement -> (range: NSRange, text: String, runs: [EditorTaintRun]) in
            // The block follows only line breaks in its replacement.
            let found = (replacement.text as NSString).range(of: trimmed.text)
            let placed =
                found.location == NSNotFound
                ? []
                : trimmed.runs.map {
                    EditorTaintRun(start: $0.start + found.location, end: $0.end + found.location, label: $0.label)
                }
            return (replacement.range, replacement.text, placed)
        }
        let current = selectedRange()
        let moves = current == placement.choiceSelection
        let selection = moves ? edit.selection : Self.mapped(current, through: edit.replacements)
        // The write lands in whatever run loop pass the store's answer resumes in, and the event group of that pass
        // may still hold the typing before it; a new group keeps the write its own Undo. Level 1 is only the event
        // group: an explicit group under it is level 2.
        if let undo = undoManager, undo.groupsByEvent, undo.groupingLevel == 1 {
            undo.endUndoGrouping()
            undo.beginUndoGrouping()
        }
        guard replace(edits, selecting: selection, actionName: actionName) else { return false }
        if moves { scrollRangeToVisible(edit.selection) }
        announce(announcement)
        return true
    }

    /// `block` without its leading and trailing line breaks, and `runs` clipped and shifted to match.
    static func trimmingLineBreaks(_ block: String, runs: [EditorTaintRun]) -> (text: String, runs: [EditorTaintRun]) {
        let units = block as NSString
        var start = 0
        var end = units.length
        let breaks: Set<unichar> = [0x0A, 0x0D]
        while start < end, breaks.contains(units.character(at: start)) { start += 1 }
        while end > start, breaks.contains(units.character(at: end - 1)) { end -= 1 }
        let clipped = runs.compactMap { run -> EditorTaintRun? in
            let lower = max(run.start, start)
            let upper = min(run.end, end)
            return lower < upper ? EditorTaintRun(start: lower - start, end: upper - start, label: run.label) : nil
        }
        return (units.substring(with: NSRange(location: start, length: end - start)), clipped)
    }

    /// `range` after `replacements` (ranges in the text before them, not overlapping).
    static func mapped(_ range: NSRange, through replacements: [(range: NSRange, text: String)]) -> NSRange {
        replacements.sorted { $0.range.location > $1.range.location }.reduce(range) { range, replacement in
            shifted(
                range, past: replacement.range, delta: (replacement.text as NSString).length - replacement.range.length)
        }
    }
}
