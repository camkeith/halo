/// One of Halo's own text views that dictation writes into in process (add-notes-editor design.md D8): no
/// pasteboard write, no synthetic key and no AX call. The App returns one from `TextInserter.ownTarget` when Halo
/// is frontmost and the key window's first responder is an editable note editor.
public protocol OwnTextTarget: AnyObject {
    /// Inserts `text` at the caret as the owner's own words, as one undo group; a view that is busy queues it and
    /// inserts it when it is editable again, never dropping it.
    @MainActor func insert(_ text: String)
}
