import AppKit
import HaloUI

/// Moves the current queue presentation between the foreground window and the passive panel.
@MainActor final class AppNotificationToasts: NoticeToastSink {
    private let inline = WindowNotificationToast()
    private let background = BackgroundNotificationToast()
    private let keyWindow: @MainActor () -> NSWindow?
    private let currentPasteTarget: @MainActor () -> pid_t?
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
        let settingsPane: String?
        let surface: NoticeQueue.Surface
    }

    private var rendered: Rendered?
    private var hovering = false
    private var focused = false

    init(
        currentPasteTarget: @escaping @MainActor () -> pid_t? = AppNotificationToasts.pasteTarget,
        keyWindow: @escaping @MainActor () -> NSWindow?
    ) {
        self.currentPasteTarget = currentPasteTarget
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
        // Settings publishes on the main actor. Retire the old card before the new pane can report interaction.
        observers.append(
            NotificationCenter.default.addObserver(
                forName: SettingsTabViewController.selectionDidChange, object: nil, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.render() }
            })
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
        let feature = shown.flatMap { center?.featureToast(for: $0.notice) }
        guard let shown, shown.notice.row != .personal || personal != nil,
            shown.notice.featureID == nil || feature != nil
        else {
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
        let pasteTarget = notice.action?.effect == .pasteLast ? currentPasteTarget() : nil
        let inWindow = window != nil
        let settingsPane = (window?.contentViewController as? SettingsTabViewController)?.selection.label
        if rendered?.id == id && rendered?.notice == notice && rendered?.pasteTarget == pasteTarget
            && rendered?.inWindow == inWindow && rendered?.settingsPane == settingsPane
            && rendered?.surface == shown.surface && renderedWindow === window
        {
            return
        }

        let releasesInteraction = shown.pausedRemaining != nil
        hovering = false
        focused = false
        let next = Rendered(
            id: id, notice: notice, pasteTarget: pasteTarget, inWindow: inWindow, settingsPane: settingsPane,
            surface: shown.surface)
        rendered = next
        renderedWindow = window
        let viewID = next.viewID

        let action = renderedAction()
        let secondary = renderedSecondaryAction().map {
            NotificationToast.SecondaryAction(title: $0.title, hint: feature?.secondary?.hint, perform: $0.perform)
        }
        let toast = NotificationToast(
            message: personal?.notice.message ?? notice.accessibilityTitle, detail: notice.accessibilityDetail,
            actionTitle: action?.title, actionHint: personal?.notice.actionHint ?? feature?.primary?.hint,
            onAction: action?.perform, secondaryAction: secondary,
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

    func renderedAction() -> (title: String, perform: @MainActor () -> Void)? {
        guard let rendered, let action = rendered.notice.action else { return nil }
        let isPaste = action.effect == .pasteLast
        guard !isPaste || rendered.pasteTarget != nil else { return nil }
        return (
            isPaste ? "Paste into the current app" : action.verb,
            { [weak self] in
                guard let self, self.rendered?.viewID == rendered.viewID else { return }
                if isPaste, currentPasteTarget() != rendered.pasteTarget { return }
                center?.actOnCard(rendered.notice, presentationID: rendered.id, surface: rendered.surface)
            }
        )
    }

    /// A feature toast's second action (`NoticeCenter.FeatureToast.secondary`), bound to this presentation.
    func renderedSecondaryAction() -> (title: String, perform: @MainActor () -> Void)? {
        guard let rendered, let secondary = center?.featureToast(for: rendered.notice)?.secondary else { return nil }
        return (
            secondary.title,
            { [weak self] in
                guard let self, self.rendered?.viewID == rendered.viewID else { return }
                center?.actOnFeature(
                    rendered.notice, secondary: true, presentationID: rendered.id, surface: rendered.surface)
            }
        )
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
