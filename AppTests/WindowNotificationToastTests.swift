import AppKit
import ApplicationServices
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite struct WindowNotificationToastTests {
    /// In a display's top row the pointer stands at its `maxY`, and no display was found: the notice, the question
    /// whether to record a call among them, was dropped.
    @Test func aNoticeFindsItsDisplayFromEveryEdge() throws {
        for screen in NSScreen.screens {
            let frame = screen.frame
            for point in [
                CGPoint(x: frame.midX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY),
                CGPoint(x: frame.midX, y: frame.midY), CGPoint(x: frame.maxX - 1, y: frame.minY + 1),
            ] {
                #expect(BackgroundNotificationToast.screen(under: point)?.frame == frame, "\(point) on \(frame)")
            }
        }
        #expect(BackgroundNotificationToast.screen(under: CGPoint(x: -90_000, y: -90_000)) != nil)
    }

    @Test(arguments: [101, 202, nil] as [pid_t?])
    func pasteChecksItsRenderedTargetAtDispatch(frontmostAtDispatch: pid_t?) throws {
        let window = MainWindowController.makeWindow()
        defer { window.close() }
        let session = UUID()
        var pasted: [UUID] = []
        @MainActor final class Target { var pid: pid_t? = 101 }
        let target = Target()
        let center = NoticeCenter(
            .init(
                clock: { 10 }, announce: { _ in }, defaults: LibraryTestStore.defaults(),
                effects: .init(pasteLast: { pasted.append($0) })))
        let router = AppNotificationToasts(currentPasteTarget: { target.pid }, keyWindow: { window })
        center.toast = router
        center.dictationEnded(
            .failed(.copiedInstead(.couldNotType, appName: "Notes")), sessionID: session, context: .init())
        let shown = try #require(center.queue.visible)
        let action = try #require(router.renderedAction())
        #expect(action.title == "Paste into the current app")
        target.pid = frontmostAtDispatch
        action.perform()
        if frontmostAtDispatch == 101 {
            action.perform()
            #expect(pasted == [session])
            #expect(center.queue.visible == nil)
        } else {
            #expect(pasted.isEmpty)
            #expect(center.queue.visible?.presentationID == shown.presentationID)
        }
        #expect(!window.isVisible)
    }

    @Test func featureToastRendersBothActionsBoundToItsPresentation() throws {
        let window = MainWindowController.makeWindow()
        defer { window.close() }
        var ran: [String] = []
        let center = NoticeCenter(.init(clock: { 10 }, announce: { _ in }, defaults: LibraryTestStore.defaults()))
        let router = AppNotificationToasts(currentPasteTarget: { nil }, keyWindow: { window })
        center.toast = router
        center.postToast(
            .init(
                key: "meeting.stop.1", title: "Recording stopped",
                primary: .init("Resume") {
                    ran.append("resume")
                    return true
                },
                secondary: .init("Delete", hint: "Move this meeting to Trash.") {
                    ran.append("delete")
                    return true
                }))
        let primary = try #require(router.renderedAction())
        let secondary = try #require(router.renderedSecondaryAction())
        #expect(primary.title == "Resume")
        #expect(secondary.title == "Delete")

        secondary.perform()
        primary.perform()
        secondary.perform()
        #expect(ran == ["delete"])
        #expect(center.queue.visible == nil)
        #expect(router.renderedSecondaryAction() == nil)
        #expect(!window.isVisible)
    }

    @Test func replacingNoticeResizesAboveHostedContentWithoutMovingFocus() async throws {
        let window = ToastContentWindow(
            contentRect: .zero, styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        let editor = NSTextField(string: "Current draft")
        let root = Color.clear.overlay(alignment: .bottomLeading) {
            HostedEditor(field: editor)
                .frame(width: 125, height: 28)
                .padding(.leading, 25)
                .padding(.bottom, 50)
        }
        let controller = NSHostingController(rootView: window.contentWithToast(root))
        window.contentViewController = controller
        controller.sizingOptions = []
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 720, height: 480))
        defer { window.close() }
        let content = try #require(window.contentView)
        let container = try #require(content.superview)
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return editor.window === window && !editor.bounds.isEmpty
        }
        try #require(window.makeFirstResponder(editor))
        let responder = try #require(window.firstResponder)
        try #require(responder === editor || responder === editor.currentEditor())
        let pointOutsideCard = editor.convert(NSPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: container)
        let hitBeforeToast = try #require(content.hitTest(pointOutsideCard))
        let fieldEditor = editor.currentEditor()
        try #require(
            hitBeforeToast === editor || hitBeforeToast.isDescendant(of: editor)
                || hitBeforeToast === fieldEditor || fieldEditor.map { hitBeforeToast.isDescendant(of: $0) } == true)
        let host = WindowNotificationToast()
        defer { host.dismiss() }
        let originalViews = container.subviews.map(ObjectIdentifier.init)

        func positionedHeight(id: UUID) async throws -> CGFloat {
            try await waitUntil {
                container.layoutSubtreeIfNeeded()
                guard let view = marker(in: content, id: id) else { return false }
                return !view.bounds.isEmpty
            }
            let view = try #require(marker(in: content, id: id))
            container.layoutSubtreeIfNeeded()
            let safe = content.convert(content.safeAreaRect, to: nil)
            let frame = view.convert(view.bounds, to: nil)
            let inset = HaloTokens.Layout.contentInset
            #expect(abs(frame.width - min(360, safe.width - 2 * inset)) < 0.5)
            #expect(abs(frame.maxX - (safe.maxX - inset)) < 0.5)
            #expect(abs(frame.minY - (safe.minY + inset)) < 0.5)
            #expect(frame.height > 0 && frame.maxY <= safe.maxY)
            return frame.height
        }

        let first = UUID()
        let short = NotificationToast(message: "Recovered a dictation.", onDismiss: {})
        try #require(host.show(marked(short, id: first), id: first, in: window))
        let shortHeight = try await positionedHeight(id: first)
        #expect(window.firstResponder === responder)
        #expect(content.hitTest(pointOutsideCard) === hitBeforeToast)

        let detail = Array(
            repeating: "The draft and original audio are available in your Dictations library.", count: 4
        ).joined(separator: " ")
        let second = UUID()
        let detailed = NotificationToast(message: "Recovered a dictation.", detail: detail, onDismiss: {})
        try #require(host.show(marked(detailed, id: second), id: second, in: window))
        let detailHeight = try await positionedHeight(id: second)
        #expect(detailHeight > shortHeight)
        #expect(window.contentViewController === controller)
        #expect(window.firstResponder === responder)

        let oversized = String(repeating: "Unusually long external device name ", count: 200)
        let actionToast = NotificationToast(
            message: oversized, detail: oversized, actionTitle: "Choose a microphone", onAction: {}, onDismiss: {})
        let third = UUID()
        try #require(host.show(marked(actionToast, id: third), id: third, in: window))
        window.setContentSize(NSSize(width: 240, height: 480))
        let narrowHeight = try await positionedHeight(id: third)
        #expect(narrowHeight <= 220)

        host.dismiss()
        try await waitUntil {
            container.layoutSubtreeIfNeeded()
            return marker(in: content, id: third) == nil
        }
        #expect(container.subviews.map(ObjectIdentifier.init) == originalViews)
        #expect(window.contentView === content)
        #expect(window.firstResponder === responder)
    }

    /// A meeting outcome's toast (#116) mounts in the key window without moving its first responder, and its
    /// buttons are bound to the stop that posted it.
    @Test func meetingToastKeepsTheKeyWindowsFirstResponder() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let window = ToastContentWindow(
            contentRect: .zero, styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        let editor = NSTextField(string: "Current draft")
        let root = Color.clear.overlay(alignment: .topLeading) {
            HostedEditor(field: editor).frame(width: 125, height: 28).padding(25)
        }
        let controller = NSHostingController(rootView: window.contentWithToast(root))
        window.contentViewController = controller
        controller.sizingOptions = []
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 720, height: 480))
        defer { window.close() }
        let content = try #require(window.contentView)
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return editor.window === window && !editor.bounds.isEmpty
        }
        try #require(window.makeFirstResponder(editor))
        let responder = try #require(window.firstResponder)

        let center = NoticeCenter(.init(clock: { 10 }, announce: { _ in }, defaults: LibraryTestStore.defaults()))
        let router = AppNotificationToasts(currentPasteTarget: { nil }, keyWindow: { window })
        center.toast = router
        rig.settings.consentReminder = false
        rig.coordinator.onToast = { _, toast in center.postToast(toast) }
        rig.coordinator.onRetireToast = { center.retireToast(key: $0) }
        await rig.coordinator.start(source: .manual)
        let id = try #require(rig.coordinator.currentMeetingID)
        await rig.coordinator.stop(reason: .silence)

        try await waitUntil { window.toastPresentation.item != nil }
        #expect(center.queue.visible?.notice.title == "Recording stopped: no one spoke.")
        #expect(router.renderedAction()?.title == "Resume")
        #expect(router.renderedSecondaryAction()?.title == "Delete")
        #expect(window.firstResponder === responder)

        try #require(router.renderedAction()).perform()
        #expect(await rig.until { rig.coordinator.currentMeetingID == id })
        try await waitUntil { window.toastPresentation.item == nil }
        #expect(window.firstResponder === responder)
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
    }

    @Test func switchingSettingsTabsMountsTheCardOnlyInTheSelectedPane() async throws {
        let window = SettingsWindowController.makeWindow(
            tabs: [
                .init(label: "One", symbol: "1.circle", view: AnyView(Color.clear)),
                .init(label: "Two", symbol: "2.circle", view: AnyView(Color.clear)),
            ], selectedIndex: 0)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? SettingsTabViewController)
        let content = tabs.view
        let firstPane = try #require(tabs.tabViewItems[0].viewController?.view)
        let secondPane = try #require(tabs.tabViewItems[1].viewController?.view)
        let owner = try #require(window as? ToastContentWindow)
        let host = WindowNotificationToast()
        let id = UUID()
        let toast = marked(NotificationToast(message: "Ready", onDismiss: {}), id: id)
        try #require(host.show(toast, id: id, in: window))

        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return marker(in: firstPane, id: id)?.window === window
        }
        #expect(marker(in: secondPane, id: id)?.window !== window)
        tabs.selectedTabViewItemIndex = 1
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return marker(in: secondPane, id: id)?.window === window && marker(in: firstPane, id: id)?.window !== window
        }
        #expect(owner.toastPresentation.item?.id == id)
        #expect(window.contentViewController === tabs)

        host.dismiss()
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return marker(in: content, id: id) == nil
        }
    }

    @Test func switchingSettingsTabsReleasesInteractionWithoutConsumingTheAction() async throws {
        let window = SettingsWindowController.makeWindow(
            tabs: [
                .init(label: "One", symbol: "1.circle", view: AnyView(Color.clear)),
                .init(label: "Two", symbol: "2.circle", view: AnyView(Color.clear)),
            ], selectedIndex: 0)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? SettingsTabViewController)
        let owner = try #require(window as? ToastContentWindow)
        let router = AppNotificationToasts(keyWindow: { window })
        var announcements: [String] = []
        let center = NoticeCenter(
            .init(clock: { 10 }, announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        center.toast = router
        var committed: [String] = []
        center.postPersonal(.init(.teachHaloConfirm(text: "Fixture")) { committed.append("Fixture") })
        let shown = try #require(center.queue.visible)
        let oldView = try #require(owner.toastPresentation.item?.id)
        let obsoleteAction = try #require(router.renderedAction()).perform
        center.setToastInteraction(true, presentationID: shown.presentationID)
        try #require(center.queue.visible?.pausedRemaining != nil)

        tabs.selectedTabViewItemIndex = 1
        try await waitUntil {
            owner.toastPresentation.item?.id != oldView && center.queue.visible?.deadline != nil
        }
        #expect(center.queue.visible?.presentationID == shown.presentationID)
        #expect(announcements == [shown.notice.announce.text])
        obsoleteAction()
        #expect(committed.isEmpty)
        let currentAction = try #require(router.renderedAction()).perform
        currentAction()
        currentAction()
        #expect(committed == ["Fixture"])
        #expect(owner.toastPresentation.item == nil)
    }

    private func marked(_ toast: NotificationToast, id: UUID) -> some View {
        toast.background { CardMarker(id: id).allowsHitTesting(false) }
    }

    private func marker(in view: NSView, id: UUID) -> NSView? {
        allViews(in: view).first { $0.identifier == CardMarker.identifier(for: id) }
    }

    private struct HostedEditor: NSViewRepresentable {
        let field: NSTextField

        func makeNSView(context: Context) -> NSTextField { field }

        func updateNSView(_ field: NSTextField, context: Context) {}
    }

    private struct CardMarker: NSViewRepresentable {
        let id: UUID

        static func identifier(for id: UUID) -> NSUserInterfaceItemIdentifier {
            NSUserInterfaceItemIdentifier("toast-card-" + id.uuidString)
        }

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = Self.identifier(for: id)
            return view
        }

        func updateNSView(_ nsView: NSView, context: Context) {
            nsView.identifier = Self.identifier(for: id)
        }
    }

    enum Destination: CaseIterable {
        case library, dictionary

        @MainActor func window(privateText: String) -> NSWindow {
            switch self {
            case .library:
                var state = LibraryFixtures.state(destination: .section(.notes), mode: .list)
                state.snapshot.notes = (0..<64).map {
                    LibraryItem(id: "note-\($0)", title: "\(privateText) \($0)", createdAt: LibraryFixtures.now)
                }
                return LibraryFixtures.window(state)
            case .dictionary:
                let rows = (0..<64).map {
                    DictionarySettingsViewState.Row(id: "word-\($0)", word: "\(privateText) \($0)")
                }
                return SettingsFixtures.dictionaryWindow(DictionarySettingsViewState(rows: rows))
            }
        }

        @MainActor var outcomes: (older: HaloNotice, newer: HaloNotice) {
            switch self {
            case .library:
                (NoticeCatalog.library(.changeNotMade(.invalidTag)), NoticeCatalog.library(.changeNotMade(.tagExists)))
            case .dictionary:
                (
                    SettingsPaneOutcome.refused(.words, .unsupportedFormat).notice,
                    SettingsPaneOutcome.refused(.words, .tooLarge).notice
                )
            }
        }
    }

    private func captureTable(in window: NSWindow, selectedRow: Int = 29) async throws
        -> (toastID: () -> UUID?, check: () -> Void)
    {
        let owner = try #require(window as? ToastContentWindow)
        let content = try #require(window.contentView)
        let container = try #require(content.superview)
        func mountedTable() -> NSTableView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSTableView }.first { $0.numberOfRows == 64 }
        }
        try await waitUntil { mountedTable() != nil }
        let table = try #require(mountedTable())
        let scroll = try #require(table.enclosingScrollView)
        try #require(window.makeFirstResponder(table))
        let selection = IndexSet(integer: selectedRow)
        table.selectRowIndexes(selection, byExtendingSelection: false)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: selectedRow - 5).minY + 5))
        scroll.reflectScrolledClipView(clip)
        try #require(clip.bounds.minY > 0 && table.selectedRowIndexes == selection)
        let origin = clip.bounds.origin
        let responder = try #require(window.firstResponder)
        let original = container.subviews.map(ObjectIdentifier.init)
        func toastID() -> UUID? { owner.toastPresentation.item?.id }
        func checkWindow() {
            container.layoutSubtreeIfNeeded()
            #expect(window.contentView === content)
            #expect(mountedTable() === table)
            #expect(table.enclosingScrollView?.contentView === clip)
            #expect(table.window === window)
            #expect(window.firstResponder === responder)
            #expect(table.selectedRowIndexes == selection)
            #expect(clip.bounds.origin == origin)
            #expect(container.subviews.map(ObjectIdentifier.init) == original)
        }

        return (toastID, checkWindow)
    }

    @Test(arguments: Destination.allCases)
    func passiveOutcomePreservesMountedSelectionScrollAndTeachAction(destination: Destination) async throws {
        let privateText = "Private fixture 7C93"
        let window = destination.window(privateText: privateText)
        defer { window.close() }
        let state = try await captureTable(in: window)
        var announcements: [String] = []
        let center = NoticeCenter(
            .init(clock: { 10 }, announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        let router = AppNotificationToasts(keyWindow: { window })
        center.toast = router
        var conditions = center.queue.conditions
        conditions.presenting = true
        center.apply(conditions)
        let (older, newer) = destination.outcomes
        center.post(older)
        center.hotkeyDown()
        center.post(newer)
        conditions.presenting = false
        conditions.dictationActive = true
        center.apply(conditions)
        #expect(state.toastID() == nil)
        #expect(announcements.isEmpty)
        state.check()

        conditions.dictationActive = false
        center.apply(conditions)
        let first = try #require(center.queue.visible)
        #expect(first.notice == newer)
        let mounted = try #require(state.toastID())
        #expect(announcements == [newer.announce.text])
        state.check()

        var taught: [String] = []
        center.postPersonal(.init(.teachHaloConfirm(text: privateText)) { taught.append(privateText) })
        center.post(older)
        let replacement = try #require(center.queue.visible)
        #expect(replacement.notice == older)
        center.closeCard(presentationID: first.presentationID, surface: first.surface)
        #expect(center.queue.visible?.presentationID == replacement.presentationID)
        #expect(state.toastID() != nil && state.toastID() != mounted)
        state.check()

        center.closeCard(presentationID: replacement.presentationID, surface: replacement.surface)
        let teach = try #require(center.queue.visible)
        #expect(center.personalNotice(for: teach.notice)?.notice == .teachHaloConfirm(text: privateText))
        #expect(taught.isEmpty)
        center.actOnCard(teach.notice, presentationID: teach.presentationID, surface: teach.surface)
        center.actOnCard(teach.notice, presentationID: teach.presentationID, surface: teach.surface)
        #expect(taught == [privateText])
        #expect(announcements == [newer.announce.text, older.announce.text, teach.notice.announce.text])
        #expect(announcements.allSatisfy { !$0.contains(privateText) })
        #expect(state.toastID() == nil)
        state.check()
    }

    @Test func sameToastMovesFromLibraryToDictionaryWhenTheKeyWindowChanges() async throws {
        let word = "Private fixture 7C93"
        let library = Destination.library.window(privateText: word)
        let dictionary = Destination.dictionary.window(privateText: word)
        defer {
            library.close()
            dictionary.close()
        }
        let source = try await captureTable(in: library)
        let destination = try await captureTable(in: dictionary, selectedRow: 41)
        @MainActor final class KeyWindow { var current: NSWindow? }
        let keyWindow = KeyWindow()
        keyWindow.current = library
        let router = AppNotificationToasts(keyWindow: { keyWindow.current })
        defer { withExtendedLifetime(router) {} }
        var announcements: [String] = []
        let center = NoticeCenter(
            .init(clock: { 10 }, announce: { announcements.append($0.text) }, defaults: LibraryTestStore.defaults()))
        center.toast = router
        var taught: [String] = []
        center.postPersonal(.init(.teachHaloConfirm(text: word)) { taught.append(word) })
        let shown = try #require(center.queue.visible)
        try #require(source.toastID() != nil && destination.toastID() == nil)
        let oldView = try #require(source.toastID())
        center.setToastInteraction(true, presentationID: shown.presentationID)
        try #require(center.queue.visible?.pausedRemaining != nil)

        // The app-level observer reads the newly key window on its next main-actor turn.
        keyWindow.current = dictionary
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: library)
        try await waitUntil { source.toastID() == nil && destination.toastID() != nil }
        #expect(destination.toastID() != oldView)
        #expect(center.queue.visible?.presentationID == shown.presentationID)
        #expect(center.queue.visible?.pausedRemaining == nil && center.queue.visible?.deadline != nil)
        #expect(announcements == [shown.notice.announce.text] && taught.isEmpty)
        source.check()
        destination.check()

        center.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        center.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
        #expect(taught == [word] && announcements == [shown.notice.announce.text])
        #expect(source.toastID() == nil && destination.toastID() == nil)
        #expect(!library.isVisible && !dictionary.isVisible)
        source.check()
        destination.check()
    }

    @Test(
        .enabled(if: AXIsProcessTrusted()),
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        .serialized, arguments: Destination.allCases
    )
    func visibleKeyWindowExposesOnlyPublicOutcomeText(destination: Destination) async throws {
        let privateText = "Private fixture 7C93"
        let window = destination.window(privateText: privateText)
        defer { window.close() }
        let identifier = "toast-inline-" + UUID().uuidString
        window.setAccessibilityIdentifier(identifier)
        window.makeKeyAndOrderFront(nil)
        try await waitUntil { window.isVisible && window.isKeyWindow && NSApp.keyWindow === window }
        try #require(window.isVisible && window.isKeyWindow && NSApp.keyWindow === window)

        let owner = try #require(window as? ToastContentWindow)
        let center = NoticeCenter(.init(clock: { 10 }, announce: { _ in }, defaults: LibraryTestStore.defaults()))
        let router = AppNotificationToasts(keyWindow: { window })
        defer { withExtendedLifetime((router, center)) {} }
        center.toast = router
        let notice = destination.outcomes.newer
        center.post(notice)
        let mounted = try #require(owner.toastPresentation.item?.id)

        let detail = try #require(notice.accessibilityDetail)
        var result: (title: Bool, detail: Bool, privateText: Bool)?
        try await waitUntil {
            try #require(window.isVisible && window.isKeyWindow && NSApp.keyWindow === window)
            let nodes = AXTree.read(windowIdentifier: identifier)
            result = Self.toastText(in: nodes, privateText: privateText).map {
                ($0.labels.contains(notice.accessibilityTitle), $0.labels.contains(detail), $0.containsPrivateText)
            }
            return result?.privateText == true || (result?.title == true && result?.detail == true)
        }
        #expect(window.isVisible && window.isKeyWindow && NSApp.keyWindow === window)
        #expect(owner.toastPresentation.item?.id == mounted)
        let observed = try #require(result, "Expected one Dismiss notification button in a distinct toast group.")
        #expect(observed.title)
        #expect(observed.detail)
        #expect(!observed.privateText)
    }

    @Test(arguments: [nil, kAXTitleAttribute, kAXValueAttribute])
    func toastPrivacyChecksSecondaryTextOnlyInsideItsGroup(privateAttribute: String?) throws {
        let sentinel = "Private fixture 7C93"
        let group = "/AXWindow/AXGroup"
        func node(_ role: String, parent: String, attributes: [String: String] = [:]) -> AXNode {
            let text = AXTree.accessibleText(role: role) { attributes[$0] }
            let path = parent + "/" + role + (text.label.isEmpty ? "" : "(\(text.label))")
            return AXNode(
                role: role, subrole: "", label: text.label, value: attributes[kAXValueAttribute] ?? "", frame: nil,
                focused: false, textValues: text.values, path: path, isHeader: false, inner: [])
        }
        var message = [kAXDescriptionAttribute: "Public outcome"]
        if let privateAttribute { message[privateAttribute] = sentinel }
        let nodes = [
            node("AXGroup", parent: "/AXWindow"),
            node("AXStaticText", parent: group, attributes: message),
            node("AXButton", parent: group, attributes: [kAXDescriptionAttribute: "Dismiss notification"]),
            node("AXTable", parent: "/AXWindow", attributes: [kAXValueAttribute: sentinel]),
        ]
        let observed = try #require(Self.toastText(in: nodes, privateText: sentinel))
        #expect(observed.labels.contains("Public outcome"))
        #expect(!observed.labels.contains(sentinel))
        #expect(observed.containsPrivateText == (privateAttribute != nil))
    }

    private static func toastText(in nodes: [AXNode], privateText: String) -> (
        labels: String, containsPrivateText: Bool
    )? {
        let dismiss = "Dismiss notification"
        let buttons = nodes.indices.filter { nodes[$0].role == "AXButton" && nodes[$0].label == dismiss }
        let suffix = "/AXButton(" + dismiss + ")"
        guard buttons.count == 1, let button = buttons.first, nodes[button].path.hasSuffix(suffix) else { return nil }
        let parent = String(nodes[button].path.dropLast(suffix.count))
        guard let group = nodes[..<button].lastIndex(where: { $0.role == "AXGroup" && $0.path == parent })
        else { return nil }
        // The tree is in preorder. Anonymous sibling groups may have identical paths.
        let children = nodes.dropFirst(group + 1).prefix { $0.path.hasPrefix(parent + "/") }
        let fixtureRoles = ["AXTable", "AXOutline", "AXScrollArea", "AXTabGroup"]
        guard group + children.count >= button, !children.contains(where: { fixtureRoles.contains($0.role) })
        else { return nil }
        let toast = nodes[group...(group + children.count)]
        let labels = toast.map(\.label).joined(separator: "\n")
        let containsPrivateText = toast.contains { node in node.textValues.contains { $0.contains(privateText) } }
        return (labels, containsPrivateText)
    }
}

#if DEBUG
    extension WindowNotificationToastTests {
        /// Opt-in native check on this Mac's notched display (task 2.3; harvested from 50f090bb): a passive toast
        /// beside a live pinned dial keeps the dial's focus and keys, cues the live hull once, and changes no hull
        /// path. Run with `TEST_RUNNER_HALO_NATIVE_TOAST_DIAL_QA=1` in the gui slot; never in CI.
        @Test(.enabled(if: ProcessInfo.processInfo.environment["HALO_NATIVE_TOAST_DIAL_QA"] == "1"))
        func passiveToastPreservesLivePinnedDialCommandsAndCuesTheHull() throws {
            let metrics = try #require(IslandLiveLink.deviceFixtureMetrics())
            try #require(metrics.allowsIsland)
            let suite = "halo.tests.toast-dial.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            var noticeDeps = NoticeCenter.Dependencies()
            noticeDeps.defaults = defaults
            noticeDeps.announce = { _ in }
            noticeDeps.idleSeconds = { 0 }
            let center = NoticeCenter(noticeDeps)
            let toasts = AppNotificationToasts(keyWindow: { nil })
            center.toast = toasts
            defer { toasts.setNotice(nil, center: center) }

            let pointer = NotchTestPointer()
            var actions: [DialAction] = []
            var deps = IslandHost.Dependencies(
                makeCanvas: { metrics, actions in
                    LiveNotchCanvas(metrics: metrics, level: { -100 }, actions: actions, sensor: { _ in })
                }, notices: center)
            deps.pointer = pointer.provider
            deps.monitors = pointer.monitors
            deps.popUpMenuOnScreen = { false }
            deps.haptic = {}
            deps.perform = {
                actions.append($0)
                return true
            }
            let host = IslandHost(deps)
            var snapshot = IslandHost.Snapshot()
            snapshot.metrics = metrics
            snapshot.surface = .island
            snapshot.reduceMotion = true
            host.update(snapshot)
            defer { host.update(IslandHost.Snapshot()) }
            host.showControls()
            let canvas = try #require(host.canvas as? LiveNotchCanvas)
            try #require(canvas.panel.isVisible && host.pinned)
            try #require(host.committedContent?.focus == .slot(0))
            let hull = canvas.panel.content.hull
            let hullPath = hull.hull.path
            #expect(hull.cue.animation(forKey: NotchHullLayer.cueAnimationKey) == nil)

            let previous = Set(NSApp.windows.map(ObjectIdentifier.init))
            center.postPersonal(.init(.teachHaloConfirm(text: "Synthetic dial fixture")))
            let presentation = try #require(center.queue.visible?.presentationID)
            let newPanels = NSApp.windows.compactMap { $0 as? NSPanel }.filter {
                $0.isVisible && !previous.contains(ObjectIdentifier($0))
            }
            try #require(newPanels.count == 1)
            let toastPanel = newPanels[0]
            let toastContent = try #require(toastPanel.contentView)
            #expect(hull.cue.animation(forKey: NotchHullLayer.cueAnimationKey) != nil)
            #expect(hull.hull.path == hullPath)

            func requireCoexistence() throws {
                try #require(canvas.panel.isVisible && host.pinned)
                try #require(toastPanel.isVisible && !toastPanel.isKeyWindow && !toastPanel.canBecomeKey)
                try #require(toastPanel.contentView === toastContent)
                try #require(center.queue.visible?.presentationID == presentation)
            }
            try requireCoexistence()
            try #require(host.committedContent?.focus == .slot(0))
            host.dialKey(.right)
            try #require(host.committedContent?.focus == .slot(4))
            try requireCoexistence()
            host.dialKey(.activate)
            #expect(actions == [.openDictations])
            try requireCoexistence()
        }
    }
#endif
