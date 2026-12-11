import AppKit
import HaloUI

/// Moves the current queue presentation between the foreground window and the passive panel.
@MainActor final class AppNotificationToasts: NoticeToastSink {
    private let inline = WindowNotificationToast()
    private let background = BackgroundNotificationToast()
    private let keyWindow: @MainActor () -> NSWindow?
    private var observers: [any NSObjectProtocol] = []
    private var workspaceObserver: (any NSObjectProtocol)?
    private weak var center: NoticeCenter?
    private var shown: NoticeQueue.Shown?
    private weak var renderedWindow: NSWindow?
    private struct Rendered {
        let id: UUID
        let viewID = UUID()
        let notice: HaloNotice
        let pasteTarget: pid_t?
        let inWindow: Bool
        let surface: NoticeQueue.Surface
    }

    private var rendered: Rendered?
    private var hovering = false
    private var focused = false

    init(keyWindow: @escaping @MainActor () -> NSWindow?) {
        self.keyWindow = keyWindow
        let events = [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
        ]
        observers = events.map { event in
            NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.render() }
            }
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.render() }
        }
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        inline.dismiss()
        background.dismiss()
    }

    func setNotice(_ notice: NoticeQueue.Shown?, center: NoticeCenter) {
        self.center = center
        shown = notice
        render()
    }

    private func render() {
        let personal = shown.flatMap { center?.personalNotice(for: $0.notice) }
        guard let shown, shown.notice.row != .personal || personal != nil else {
            if rendered != nil {
                inline.dismiss()
                background.dismiss()
                rendered = nil
                renderedWindow = nil
                hovering = false
                focused = false
            }
            return
        }

        let window = keyWindow()
        let id = shown.presentationID
        let notice = shown.notice
        let pasteTarget = notice.action?.effect == .pasteLast ? Self.pasteTarget() : nil
        let inWindow = window != nil
        if rendered?.id == id && rendered?.notice == notice && rendered?.pasteTarget == pasteTarget
            && rendered?.inWindow == inWindow && rendered?.surface == shown.surface && renderedWindow === window
        {
            return
        }

        let releasesInteraction = shown.pausedRemaining != nil
        hovering = false
        focused = false
        let next = Rendered(
            id: id, notice: notice, pasteTarget: pasteTarget, inWindow: inWindow, surface: shown.surface)
        rendered = next
        renderedWindow = window
        let viewID = next.viewID

        let action = notice.action.flatMap { $0.effect != .pasteLast || pasteTarget != nil ? $0 : nil }
        let actionTitle = action?.effect == .pasteLast ? "Paste into the current app" : action?.verb
        let toast = NotificationToast(
            message: personal?.notice.message ?? notice.accessibilityTitle, detail: notice.accessibilityDetail,
            actionTitle: actionTitle, actionHint: personal?.notice.actionHint,
            onAction: { [weak self] in
                guard let self, rendered?.viewID == viewID else { return }
                if action?.effect == .pasteLast, Self.pasteTarget() != pasteTarget { return }
                center?.actOnCard(notice, presentationID: id, surface: shown.surface)
            },
            onDismiss: { [weak self] in
                guard let self, rendered?.viewID == viewID else { return }
                center?.closeCard(presentationID: id, surface: shown.surface)
            },
            onHoverChanged: { [weak self] in self?.interact(viewID: viewID, hovering: $0) },
            onFocusChanged: { [weak self] in self?.interact(viewID: viewID, focused: $0) })

        if let window, inline.show(toast, id: viewID, in: window) {
            background.dismiss()
        } else {
            inline.dismiss()
            if !background.show(toast, id: viewID) { rendered = nil }
        }
        if releasesInteraction { center?.setToastInteraction(false, presentationID: id) }
    }

    private static func pasteTarget() -> pid_t? {
        guard !NSApp.isActive,
            let front = NSWorkspace.shared.frontmostApplication,
            front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        return front.processIdentifier
    }

    private func interact(viewID: UUID, hovering: Bool? = nil, focused: Bool? = nil) {
        guard let rendered, rendered.viewID == viewID else { return }
        let wasInteracting = self.hovering || self.focused
        if let hovering { self.hovering = hovering }
        if let focused { self.focused = focused }
        let interacting = self.hovering || self.focused
        if wasInteracting != interacting {
            center?.setToastInteraction(interacting, presentationID: rendered.id)
        }
    }
}
