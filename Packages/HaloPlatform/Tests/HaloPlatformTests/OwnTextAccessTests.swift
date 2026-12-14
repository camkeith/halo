import AppKit
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// Halo's own windows (QA personalize-1): AX would run Halo's own calls on the AX queue and make AppKit edit a text
/// view off the main thread, so the client reaches them through `OwnTextAccess` on the main actor.
struct OwnTextAccessTests {
    /// Records every call and the thread it ran on.
    final class FakeOwnText: OwnTextAccess {
        struct Log {
            var calls: [String] = []
            var offMain = 0
            var value = "Dear "
        }

        let field: OwnTextField?
        let log = Mutex(Log())

        init(field: OwnTextField?) { self.field = field }

        func focusedField() -> OwnTextField? {
            record("focus")
            return field
        }

        func insert(_ text: String, into id: ObjectIdentifier) -> Bool {
            record("insert")
            guard id == field?.id else { return false }
            log.withLock { $0.value += text }
            return true
        }

        func state(of id: ObjectIdentifier) -> TextState? {
            record("state")
            guard id == field?.id else { return nil }
            let value = log.withLock { $0.value }
            return TextState(value: value, caret: value.utf16.count)
        }

        private func record(_ call: String) {
            let main = Thread.isMainThread
            log.withLock {
                $0.calls.append(call)
                if !main { $0.offMain += 1 }
            }
        }
    }

    final class Marker {}

    private static let field = OwnTextField(
        id: ObjectIdentifier(Marker.self), window: ObjectIdentifier(NSObject.self), role: "AXTextArea", isSecure: false)

    @Test func ownFieldIsWrittenOnTheMainThreadWithoutAX() async throws {
        let own = FakeOwnText(field: Self.field)
        // A pid no AX call could reach: the own path must answer without one.
        let client = LiveAccessibilityClient(ownPID: -42, ownText: own)
        let read = await client.focusedTarget(pid: -42)
        guard case .focused(let element) = read else {
            Issue.record("expected a focused element, got \(read)")
            return
        }
        #expect(element.role == "AXTextArea")
        #expect(element.selectedTextSettable)
        #expect(!element.isSecure)
        #expect(element.window != nil)
        #expect(element.token.rawValue >= 1 << 63)

        #expect(await client.readBack(token: element.token) == TextState(value: "Dear ", caret: 5))
        #expect(await client.write("Sam", to: element.token, proceed: { true }))
        #expect(await client.readBack(token: element.token) == TextState(value: "Dear Sam", caret: 8))
        #expect(await client.contextRead(token: element.token, window: element.window, options: .init()) == .empty)
        #expect(await client.selectedText(token: element.token) == nil)

        let log = own.log.withLock { $0 }
        #expect(log.calls == ["focus", "state", "insert", "state"])
        #expect(log.offMain == 0)
    }

    @Test func aCancelledWriteDoesNotInsert() async {
        let own = FakeOwnText(field: Self.field)
        let client = LiveAccessibilityClient(ownPID: -42, ownText: own)
        guard case .focused(let element) = await client.focusedTarget(pid: -42) else {
            Issue.record("expected a focused element")
            return
        }
        #expect(await client.write("Sam", to: element.token, proceed: { false }) == false)
        #expect(own.log.withLock { $0.value } == "Dear ")
    }

    @Test func noOwnTextFieldMeansNoFocusedElement() async {
        let client = LiveAccessibilityClient(ownPID: -42, ownText: FakeOwnText(field: nil))
        #expect(await client.focusedTarget(pid: -42) == .noFocusedElement)
    }

    @Test func aSecureOwnFieldIsReportedSecure() async {
        var secure = Self.field
        secure.isSecure = true
        secure.role = "AXTextField"
        let client = LiveAccessibilityClient(ownPID: -42, ownText: FakeOwnText(field: secure))
        guard case .focused(let element) = await client.focusedTarget(pid: -42) else {
            Issue.record("expected a focused element")
            return
        }
        #expect(element.isSecure)
    }

    @MainActor @Test func appKitAccessInsertsIntoTheFocusedTextView() {
        let view = NSTextView()
        view.string = "Dear "
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let access = AppKitOwnText { view }
        let field = access.focusedField()
        #expect(field?.id == ObjectIdentifier(view))
        #expect(field?.role == "AXTextArea")
        #expect(field?.isSecure == false)
        guard let field else { return }
        #expect(access.insert("Sam", into: field.id))
        #expect(view.string == "Dear Sam")
        #expect(access.state(of: field.id) == TextState(value: "Dear Sam", caret: 8))
        #expect(!access.insert("x", into: ObjectIdentifier(NSTextView())))
    }

    @MainActor @Test func appKitAccessSkipsReadOnlyAndNonTextResponders() {
        let readOnly = NSTextView()
        readOnly.isEditable = false
        #expect(AppKitOwnText { readOnly }.focusedField() == nil)
        #expect(AppKitOwnText { NSView() }.focusedField() == nil)
        #expect(AppKitOwnText { nil }.focusedField() == nil)
    }
}
