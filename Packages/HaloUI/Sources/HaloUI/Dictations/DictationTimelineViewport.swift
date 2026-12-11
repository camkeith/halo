import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var dictationTimelineViewport: DictationTimelineViewport?
}

/// A native primary click may reveal the entire selected row before navigation saves the list. Keep the clicked
/// row's position relative to the unobscured viewport so Back can also restore a partially visible row.
@MainActor final class DictationTimelineViewport {
    weak var probe: DictationViewportProbe.View?
    private var down: (row: Int, displacement: CGFloat)?
    private var pending: (token: UUID, id: String, displacement: CGFloat)?
    private var restoringToken: UUID?

    func observe(_ event: NSEvent) {
        guard let probe, let window = probe.window, event.window === window else { return }
        down = nil
        let table = probe.table(at: event.locationInWindow)
        if let pending, restoringToken == pending.token || table != nil { self.pending = nil }
        guard event.type == .leftMouseDown,
            event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
            let table
        else { return }
        let row = table.row(at: table.convert(event.locationInWindow, from: nil))
        guard row >= 0, let displacement = Self.displacement(of: row, in: table) else { return }
        down = (row, displacement)
    }

    func open(_ id: String) {
        guard let down, let table = probe?.collection, table.selectedRow == down.row else { return }
        pending = (UUID(), id, down.displacement)
        self.down = nil
    }

    func restoreOnReturn(showingTimeline: Bool) async {
        guard showingTimeline else {
            pending = nil
            return
        }
        guard let target = pending else { return }
        restoringToken = target.token
        defer {
            if restoringToken == target.token { restoringToken = nil }
        }
        // The list's appearance can precede installation of its native selection and final row geometry.
        // Stop on new user input or when SwiftUI cancels this appearance's task.
        for _ in 0..<60 {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            guard pending?.token == target.token else { return }
            guard let probe, probe.selection == target.id, let table = probe.collection,
                table.selectedRow >= 0, let scroll = table.enclosingScrollView,
                let current = Self.displacement(of: table.selectedRow, in: table)
            else { continue }
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.y += current - target.displacement
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
            break
        }
        pending = nil
    }

    private static func displacement(of row: Int, in table: NSTableView) -> CGFloat? {
        guard let scroll = table.enclosingScrollView, row < table.numberOfRows else { return nil }
        let clip = scroll.contentView
        let top = max(table.visibleRect.minY, table.convert(clip.bounds, from: clip).minY + scroll.contentInsets.top)
        return table.rect(ofRow: row).minY - top
    }
}

/// The owner Timeline supplies this background only while its list is mounted. Native hit testing stays with
/// the list and its row controls.
struct DictationViewportProbe: NSViewRepresentable {
    let viewport: DictationTimelineViewport
    let selection: String?

    func makeNSView(context: Context) -> View { View() }

    func updateNSView(_ view: View, context: Context) {
        view.selection = selection
        view.viewport = viewport
        viewport.probe = view
    }

    final class View: NSView {
        weak var viewport: DictationTimelineViewport?
        var selection: String?
        private var monitor: Any?

        var collection: NSTableView? {
            table(at: convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil))
        }

        func table(at windowPoint: NSPoint) -> NSTableView? {
            guard !isHiddenOrHasHiddenAncestor, bounds.contains(convert(windowPoint, from: nil)),
                let content = window?.contentView
            else { return nil }
            var hit = content.hitTest(content.convert(windowPoint, from: nil))
            while let view = hit {
                if let table = view as? NSTableView { return table }
                hit = view.superview
            }
            return nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown,
            ]) {
                [weak self] event in
                if let self, viewport?.probe === self { viewport?.observe(event) }
                return event
            }
        }
    }
}
