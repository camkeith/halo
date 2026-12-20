import Foundation

/// Renderer-independent brush for the shared Lens. All bounds are half-open. The caller supplies the viewing
/// calendar and recreates the brush when the external Lens selection or calendar changes.
struct TimeStripBrush {
    enum Handle { case start, end, window }

    private(set) var selection: DateInterval
    private let calendar: Calendar
    private let onCommit: (DateInterval) -> Void
    private var draft: DateInterval?
    private var dragHandle: Handle?

    init(selection: DateInterval, calendar: Calendar, onCommit: @escaping (DateInterval) -> Void) {
        self.selection = selection
        self.calendar = calendar
        self.onCommit = onCommit
    }

    var displayed: DateInterval { draft ?? selection }

    mutating func beginDrag(_ handle: Handle) {
        dragHandle = handle
        draft = selection
    }

    /// Pointer translation is cumulative from the start of the gesture.
    mutating func previewDrag(by days: Int) {
        guard let dragHandle else { return }
        draft = adjusted(selection, handle: dragHandle, by: days)
    }

    mutating func finishDrag() {
        guard dragHandle != nil, let draft else { return }
        commit(draft)
    }

    /// Keyboard steps accumulate in the provisional range until Apply or Cancel.
    mutating func nudge(_ handle: Handle, by days: Int) {
        guard dragHandle == nil else { return }
        draft = adjusted(displayed, handle: handle, by: days)
    }

    mutating func previewDraw(_ range: DateInterval) {
        guard dragHandle == nil else { return }
        draft = Lens.validFixedRange(range)
    }

    mutating func applyKeyboard() {
        guard dragHandle == nil, let draft else { return }
        commit(draft)
    }

    mutating func applyTyped(_ range: DateInterval?) {
        guard let range = Lens.validFixedRange(range) else { return }
        commit(range)
    }

    mutating func cancel() {
        dragHandle = nil
        draft = nil
    }

    private mutating func commit(_ range: DateInterval) {
        cancel()
        guard range != selection else { return }
        selection = range
        onCommit(range)
    }

    private func adjusted(_ range: DateInterval, handle: Handle, by days: Int) -> DateInterval {
        var lens = Lens(range: range)
        switch handle {
        case .start: lens.stepEdge(.start, by: days, calendar: calendar)
        case .end: lens.stepEdge(.end, by: days, calendar: calendar)
        case .window: lens.shiftWindow(by: days, calendar: calendar)
        }
        return lens.range ?? range
    }
}
