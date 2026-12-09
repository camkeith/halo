import AppKit
import HaloCore
import HaloUI
import SwiftUI

/// Presents the Week timed-event path. Other anchors will use the same presenter as they are wired.
@MainActor final class CalendarPopoverController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private var monitor: Any?
    private var onClose: (() -> Void)?

    func show(
        beside anchor: NSView, reduceMotion: Bool, content: CalendarEventPopoverView, onClose: @escaping () -> Void
    )
        -> Bool
    {
        guard !popover.isShown, let window = anchor.window, !anchor.visibleRect.isEmpty else { return false }
        let width: CGFloat = 320
        let placement = PopoverPlacement(
            anchor: .block(segments: [anchor.bounds], clicked: 0), visibleRect: anchor.visibleRect,
            leadingInset: 0, topInset: 0, isFlipped: anchor.isFlipped,
            viewOnScreen: window.convertToScreen(anchor.convert(anchor.bounds, to: nil)),
            screens: NSScreen.screens.map(\.visibleFrame), popoverWidth: width)
        let host = NSHostingController(
            rootView: content.frame(width: width).frame(maxHeight: max(1, placement.maxHeight)))
        host.sizingOptions = []
        popover.behavior = .applicationDefined
        popover.animates = !reduceMotion
        popover.delegate = self
        popover.contentViewController = host
        popover.contentSize = NSSize(width: width, height: min(360, max(1, placement.maxHeight)))
        self.onClose = onClose
        popover.show(
            relativeTo: placement.rect, of: anchor, preferredEdge: placement.edge.rectEdge(flipped: anchor.isFlipped))
        guard popover.isShown else {
            finishClose()
            return false
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self, weak window] event in
            if let window, event.window === window { self?.close() }
            return event
        }
        return true
    }

    func close(immediately: Bool = false) {
        if immediately { popover.animates = false }
        notifyClosed()
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) { finishClose() }

    func popoverShouldDetach(_ popover: NSPopover) -> Bool { false }

    private func finishClose() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        popover.contentViewController = nil
        notifyClosed()
    }

    private func notifyClosed() {
        let callback = onClose
        onClose = nil
        callback?()
    }
}

/// Serializes the section's Week details and Go to Date without waiting for a SwiftUI update to dismiss either.
@MainActor final class CalendarPopoverCoordinator {
    private let presenter = CalendarPopoverController()
    private let datePicker: (any CalendarDatePickerProvider)?
    private weak var eventAnchor: NSView?

    init(datePicker: (any CalendarDatePickerProvider)? = nil) {
        self.datePicker = datePicker
    }

    func openWeekEvent(_ event: CalendarOccurrence, in model: CalendarModel, calendar: Calendar, at anchor: NSView) {
        let target = CalendarObjectKey.event(event.key)
        guard model.period.view == .week, model.openPopover != target else { return }
        datePicker?.closeGoToDate()
        presenter.close(immediately: true)
        let content = CalendarEventPopoverView(model: model, event: event, calendar: calendar) { [weak self] in
            self?.presenter.close()
        }
        if presenter.show(
            beside: anchor, reduceMotion: model.reduceMotion, content: content,
            onClose: { [weak self, weak model] in
                self?.eventAnchor = nil
                if model?.openPopover == target { model?.openPopover = nil }
            })
        {
            eventAnchor = anchor
            model.openPopover = target
        }
    }

    func toggleGoToDate(
        below anchor: NSView, day: Date, trigger: NSEvent?, onClose: @escaping (CalendarGoToDateResult) -> Void
    ) {
        presenter.close(immediately: true)
        datePicker?.toggleGoToDate(below: anchor, day: day, trigger: trigger, onClose: onClose)
    }

    func dismissEvent(at anchor: NSView?) {
        guard let anchor, eventAnchor === anchor else { return }
        presenter.close()
    }
}

struct CalendarTimedEventInteraction: ViewModifier {
    let model: CalendarModel
    let event: CalendarOccurrence
    let calendar: Calendar
    let select: (CalendarObjectKey?) -> Void
    let popovers: CalendarPopoverCoordinator
    var beforeOpen: () -> Void = {}
    @State private var anchor = CalendarAnchor()

    func body(content: Content) -> some View {
        let target = CalendarObjectKey.event(event.key)
        content
            .background { CalendarAnchorView(anchor: anchor).allowsHitTesting(false) }
            .gesture(
                TapGesture(count: 2).onEnded { activate(target) }
                    .exclusively(before: TapGesture().onEnded { activate(target) })
            )
            .accessibilityAction(named: Text("Show Event Details")) { activate(target) }
            .onChange(of: model.openPopover == target) { _, shown in
                if !shown { popovers.dismissEvent(at: anchor.view) }
            }
            .onDisappear { popovers.dismissEvent(at: anchor.view) }
    }

    private func activate(_ target: CalendarObjectKey) {
        select(target)
        guard model.period.view == .week, model.openPopover != target, let view = anchor.view else { return }
        beforeOpen()
        popovers.openWeekEvent(event, in: model, calendar: calendar, at: view)
    }
}

struct CalendarEventPopoverView: View {
    let model: CalendarModel
    let event: CalendarOccurrence
    let calendar: Calendar
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text(event.title.isEmpty ? "New Event" : event.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(HaloTokens.Color.ink.color)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    let dateStyle = Date.FormatStyle(date: .complete, calendar: calendar, timeZone: calendar.timeZone)
                    Text(event.start.formatted(dateStyle))
                    if event.isAllDay {
                        Text("All day")
                    } else if calendar.isDate(event.start, inSameDayAs: event.end) {
                        Text("\(time(event.start)) to \(time(event.end))")
                    } else {
                        Text("\(time(event.start)) to \(event.end.formatted(dateStyle)), \(time(event.end))")
                    }
                    if let location = event.location, !location.isEmpty {
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                            Text("Location").foregroundStyle(HaloTokens.Color.ink2.color)
                            Text(location)
                        }
                    }
                    if let detail = model.presentedEventDetail, detail.key == event.key {
                        if let organizer = detail.organizerName { Text("From \(organizer).") }
                        if !detail.invitees.isEmpty {
                            Text("Invitees").foregroundStyle(HaloTokens.Color.ink2.color)
                            ForEach(Array(detail.invitees.enumerated()), id: \.offset) { _, invitee in
                                Text(invitee.displayName)
                            }
                        }
                        if let notes = detail.notes, !notes.isEmpty { Text(verbatim: notes) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .textSelection(.enabled)
            }
            Button("Close", action: close)
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(HaloTokens.Spacing.lg)
        .onExitCommand(perform: close)
    }

    private func time(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone))
    }
}
