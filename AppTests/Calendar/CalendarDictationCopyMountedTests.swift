import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Synchronization
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarDictationCopyMountedTests {
    @Test(arguments: [false, true])
    func nativeCopyConfirmsOnlySuccess(accepted: Bool) async throws {
        let mounted = Mounted(accepted: accepted)
        defer { mounted.close() }
        let copy = try await mounted.copyButton()
        let open = try #require(mounted.button("Open in Dictations"))
        #expect(copy.image != nil && copy.imagePosition == .imageOnly)
        #expect(copy.accessibilityLabel() == "Copy")
        #expect(copy.keyEquivalent == "c" && copy.keyEquivalentModifierMask == .command)
        #expect(open.keyEquivalent == "\r")
        let buttons = mounted.buttons()
        #expect(try #require(buttons.firstIndex(of: copy)) < #require(buttons.firstIndex(of: open)))
        #expect(mounted.host.performKeyEquivalent(with: try mounted.commandC()))
        try #require(await eventually { mounted.router.performed == [.copyDictation("words")] })
        try #require(await eventually { mounted.button(accepted ? "Copied" : "Copy") != nil })
        #expect(copy.accessibilityLabel() == (accepted ? "Copied" : "Copy"))
        #expect(mounted.closed == 0 && mounted.model.openPopover == .halo(.dictation, "words"))
        if accepted {
            try await Task.sleep(for: DictationsCopy.confirmationDuration + .milliseconds(150))
            try #require(await eventually { mounted.button("Copy") != nil })
            #expect(copy.accessibilityLabel() == "Copy")
        }
        #expect(!mounted.window.isVisible)
    }

    @Test func selectedTextRetainsItsNativeCommandC() async throws {
        let mounted = Mounted()
        defer { mounted.close() }
        let copy = try await mounted.copyButton()
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        text.string = "Selected words"
        mounted.host.addSubview(text)
        try #require(mounted.window.makeFirstResponder(text))
        text.setSelectedRange(NSRange(location: 0, length: 8))
        #expect(!copy.performKeyEquivalent(with: try mounted.commandC()))
        #expect(mounted.router.performed.isEmpty && text.selectedRange().length == 8)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(copy.performKeyEquivalent(with: try mounted.commandC()))
        try #require(await eventually { mounted.router.performed == [.copyDictation("words")] })
    }

    @Test func anotherWindowCannotTriggerTheCopyShortcut() async throws {
        let mounted = Mounted()
        defer { mounted.close() }
        _ = try await mounted.copyButton()
        let other = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        #expect(!mounted.host.performKeyEquivalent(with: try mounted.commandC(in: other)))
        #expect(mounted.router.performed.isEmpty)
    }

    enum Stale: CaseIterable { case deleted, unready, blank, replacement, unavailable }

    @Test(arguments: Stale.allCases)
    func staleCopyControlsCannotDispatch(stale: Stale) async throws {
        let mounted = Mounted()
        defer { mounted.close() }
        let copy = try await mounted.copyButton()
        switch stale {
        case .deleted: mounted.source.items.withLock { $0 = [] }
        case .unready: mounted.source.items.withLock { $0[0].state = .untranscribed }
        case .blank: mounted.source.items.withLock { $0[0].hasCopyText = false }
        case .replacement: mounted.model.openPopover = .halo(.dictation, "other")
        case .unavailable: mounted.router.available = false
        }
        await mounted.model.reloadHaloItems()
        copy.performClick(nil)
        for _ in 0..<20 { await Task.yield() }
        #expect(mounted.router.performed.isEmpty && mounted.button("Copied") == nil)
        if stale == .blank {
            #expect(await eventually { mounted.button("Copy") == nil && mounted.button("Open in Dictations") != nil })
            #expect(!mounted.host.performKeyEquivalent(with: try mounted.commandC()))
        }
    }

    enum CompletionChange: CaseIterable { case deleted, blankThenRestored, replacement, disappear }

    @Test func availabilityIsCheckedWhenTheAsyncActionDispatches() async throws {
        let mounted = Mounted()
        defer { mounted.close() }
        let copy = try await mounted.copyButton()
        copy.performClick(nil)
        mounted.router.available = false
        for _ in 0..<20 { await Task.yield() }
        #expect(mounted.router.performed.isEmpty && mounted.button("Copied") == nil)
    }

    @Test(arguments: CompletionChange.allCases)
    func lateCopyCompletionCannotConfirmAnotherOpening(change: CompletionChange) async throws {
        let mounted = Mounted(held: true)
        defer { mounted.close() }
        let copy = try await mounted.copyButton()
        copy.performClick(nil)
        try #require(await eventually { mounted.router.continuation != nil })
        switch change {
        case .deleted:
            mounted.source.items.withLock { $0 = [] }
            await mounted.model.reloadHaloItems()
        case .blankThenRestored:
            await mounted.setHasCopyText(false)
            try #require(await eventually { mounted.button("Copy") == nil })
            await mounted.setHasCopyText(true)
            _ = try await mounted.copyButton()
        case .replacement: mounted.model.openPopover = .halo(.dictation, "other")
        case .disappear:
            mounted.host.rootView = AnyView(EmptyView())
            mounted.host.layoutSubtreeIfNeeded()
            for _ in 0..<20 { await Task.yield() }
        }
        mounted.router.resume()
        for _ in 0..<20 { await Task.yield() }
        #expect(mounted.button("Copied") == nil && copy.title == "Copy")
        if change == .disappear {
            mounted.remount()
            let reopened = try await mounted.copyButton()
            #expect(reopened.title == "Copy")
        }
    }

    @Test func restoredWordsDoNotInheritAnEarlierConfirmation() async throws {
        let mounted = Mounted()
        defer { mounted.close() }
        let copy = try await mounted.copyButton()
        copy.performClick(nil)
        try #require(await eventually { mounted.button("Copied") != nil })
        await mounted.setHasCopyText(false)
        try #require(await eventually { mounted.button("Copied") == nil && mounted.button("Copy") == nil })
        await mounted.setHasCopyText(true)
        try #require(await eventually { mounted.button("Copy") != nil || mounted.button("Copied") != nil })
        #expect(mounted.button("Copy") != nil && mounted.button("Copied") == nil)
    }

    @Test func openStillUsesReturnAndClosesAfterSuccess() async throws {
        let mounted = Mounted()
        defer { mounted.close() }
        _ = try await mounted.copyButton()
        let open = try #require(mounted.button("Open in Dictations"))
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: mounted.window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(open.performKeyEquivalent(with: event))
        try #require(await eventually { mounted.closed == 1 })
        #expect(mounted.router.performed == [.openDictation("words")])
    }

    @MainActor private final class Mounted {
        let source: Source
        let model: CalendarModel
        let router: Router
        let window: NSWindow
        let host: NSHostingView<AnyView>
        var closed = 0

        init(accepted: Bool = true, held: Bool = false) {
            let date = FakeCalendar.date(9, 10)
            source = Source([
                CalendarHaloItem(
                    id: "words", kind: .dictation, start: date, end: date, title: "Shown words", hasCopyText: true)
            ])
            model = CalendarModelHarness(haloSources: [source]).model
            router = Router(accepted: accepted, held: held)
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            host = NSHostingView(rootView: AnyView(EmptyView()))
            window.contentView = host
            model.openPopover = .halo(.dictation, "words")
            remount()
        }

        func remount() {
            host.rootView = AnyView(
                CalendarDictationDetails(model: model, id: "words", calendar: .current, router: router) {
                    self.closed += 1
                })
        }

        func close() {
            router.resume()
            host.rootView = AnyView(EmptyView())
            window.close()
        }

        func setHasCopyText(_ value: Bool) async {
            source.items.withLock { $0[0].hasCopyText = value }
            await model.reloadHaloItems()
        }

        func copyButton() async throws -> NSButton {
            try #require(
                await eventually {
                    self.host.layoutSubtreeIfNeeded()
                    return self.button("Copy") != nil
                })
            return try #require(button("Copy"))
        }

        func button(_ title: String) -> NSButton? { buttons().first { $0.title == title } }

        func buttons() -> [NSButton] {
            func find(_ view: NSView) -> [NSButton] {
                (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(find)
            }
            host.layoutSubtreeIfNeeded()
            return find(host)
        }

        func commandC(in target: NSWindow? = nil) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                    windowNumber: (target ?? window).windowNumber, context: nil, characters: "c",
                    charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        }
    }

    private nonisolated final class Source: CalendarHaloItemSource {
        let kind = CalendarHaloKind.dictation
        let items: Mutex<[CalendarHaloItem]>
        init(_ items: [CalendarHaloItem]) { self.items = Mutex(items) }
        func items(in interval: DateInterval) async throws -> [CalendarHaloItem] { items.withLock { $0 } }
        func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    }

    @MainActor private final class Router: CalendarLinkRouter {
        let accepted: Bool
        let held: Bool
        var available = true
        var continuation: CheckedContinuation<Bool, Never>?
        var performed: [CalendarAction] = []

        init(accepted: Bool, held: Bool) {
            self.accepted = accepted
            self.held = held
        }
        func availability(_ action: CalendarAction) -> CalendarActionAvailability {
            available ? .shown(help: "Copies or opens the dictation") : .hidden
        }
        func isRecordIntentOn(_ key: OccurrenceKey) -> Bool { false }
        func perform(_ action: CalendarAction) async -> Bool {
            performed.append(action)
            if held { return await withCheckedContinuation { continuation = $0 } }
            return accepted
        }
        func resume() {
            continuation?.resume(returning: accepted)
            continuation = nil
        }
    }
}
