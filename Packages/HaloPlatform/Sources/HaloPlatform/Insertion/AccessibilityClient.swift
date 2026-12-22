import ApplicationServices
import Dispatch
import Foundation

/// An opaque handle to an accessibility element held by the `AccessibilityClient`. Two reads
/// of `CFEqual` elements give the same token, so comparing tokens compares elements (the D7
/// focus-change rule). The raw value has no meaning outside the client that made it.
public struct ElementToken: Sendable, Hashable {
    public let rawValue: UInt64

    /// For fakes; the live client makes its own tokens.
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

/// The focused element's facts at one read (add-dictation design.md D8).
public struct FocusedElement: Sendable, Equatable {
    public var token: ElementToken
    /// The element's `AXWindow`, nil when it has none.
    public var window: ElementToken?
    public var role: String?
    public var subrole: String?
    /// Whether `kAXSelectedTextAttribute` is settable.
    public var selectedTextSettable: Bool
    /// Whether an `AXWebArea` is among its first 8 ancestors.
    public var hasWebAreaAncestor: Bool

    public init(
        token: ElementToken, window: ElementToken?, role: String?, subrole: String?,
        selectedTextSettable: Bool, hasWebAreaAncestor: Bool
    ) {
        self.token = token
        self.window = window
        self.role = role
        self.subrole = subrole
        self.selectedTextSettable = selectedTextSettable
        self.hasWebAreaAncestor = hasWebAreaAncestor
    }

    /// The focused element is a password field.
    public var isSecure: Bool { subrole == "AXSecureTextField" }
}

/// What one read of an app's focused element found.
public enum FocusRead: Sendable, Equatable {
    /// An AX call returned `kAXErrorAPIDisabled`.
    case apiDisabled
    /// AX answered and no element has focus.
    case noFocusedElement
    /// AX did not answer (timeout or another error), or the read was not made.
    case unreadable
    case focused(FocusedElement)
}

/// A text element's value and caret, read after an insertion to verify it (D8). Held in
/// memory only and never logged.
public struct TextState: Sendable, Equatable {
    public var value: String
    /// The UTF-16 offset of the end of the selection, nil when the element has no range.
    public var caret: Int?

    public init(value: String, caret: Int?) {
        self.value = value
        self.caret = caret
    }
}

/// The selected text of the focused element, read once for a voice command in another app (add-voice-commands D10).
/// Held in memory only and never logged.
public struct SelectionRead: Sendable, Equatable {
    /// The most selected text a command reads, in UTF-8 bytes. When the app reports the selection's range, a longer
    /// selection is refused before its text is read. Without a range the text is read first and then refused, so it
    /// leaves the app but is dropped at once, never kept or shown.
    public static let maximumBytes = 65_536

    /// Empty when `isTooLong`.
    public var text: String
    /// The selection is over `maximumBytes`; its text was not read.
    public var isTooLong: Bool
    /// The selection in UTF-16 units, nil when the element has no `kAXSelectedTextRangeAttribute`.
    public var range: Range<Int>?
    /// The selection on the screen (`kAXBoundsForRangeParameterizedAttribute`), else the element's frame, in AX
    /// coordinates: global, from the top left of the main display. Nil when neither could be read.
    public var bounds: CGRect?

    public init(text: String, isTooLong: Bool = false, range: Range<Int>?, bounds: CGRect?) {
        self.text = text
        self.isTooLong = isTooLong
        self.range = range
        self.bounds = bounds
    }
}

/// The AX calls insertion makes (D8). Every call on another app runs on one dedicated queue, never on the main
/// thread. A call on Halo's own elements runs on the main thread (`AXCallThread`, add-dictation D20), because macOS
/// answers it in process on the calling thread. Elements stay inside the client and callers hold `ElementToken`s.
public protocol AccessibilityClient: Sendable {
    /// The focused element of the app with this pid, read from the app's element.
    func focusedTarget(pid: pid_t) async -> FocusRead
    /// Sets `kAXSelectedTextAttribute` when `proceed` is still true. False when it is not, the call
    /// failed, or the token is unknown. The thread that writes (the AX queue, or the main thread for
    /// Halo's own pid) reads `proceed` immediately before it sets the attribute, so a cancel that
    /// arrives while this call is already awaited does not write.
    func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool
    /// The element's string value and caret; nil when it exposes no readable string value.
    func readBack(token: ElementToken) async -> TextState?
    /// Reads the app element's `AXRole` once, which makes Chromium and Electron build their
    /// AX tree. Sets no attribute.
    func readRole(pid: pid_t) async
    /// The one context read of a dictation (add-personalization D8): one job on the AX queue (on the main thread for
    /// Halo's own element), bounded by `ContextReadWalker`. Empty when the token is unknown. Mints no tokens.
    func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead
    /// The element's `kAXSelectedTextAttribute`, for Teach Halo (add-personalization D13): one user-initiated read
    /// outside any dictation. Nil when the token is unknown or the attribute cannot be read.
    func selectedText(token: ElementToken) async -> String?
    /// A voice command's one read of the selection (add-voice-commands D10): its range, its text up to
    /// `SelectionRead.maximumBytes` and its bounds, in one job (on the main thread for Halo's own element). Nil when
    /// the token is unknown or the selected text cannot be read.
    func selection(token: ElementToken) async -> SelectionRead?
    /// Whether text is selected in an element whose `selection(token:)` is nil. A page or a message being read answers
    /// neither the selected text nor its range, only the length of a selection. Reads no text; false when unknown.
    func holdsSelection(token: ElementToken) async -> Bool
    /// Sets the element's `kAXSelectedTextRangeAttribute` to `range` (UTF-16 units), for a voice command's Undo. False
    /// when the token is unknown or the app refused it. Changes no text.
    func select(_ range: Range<Int>, token: ElementToken) async -> Bool
}

extension AccessibilityClient {
    /// A client that cannot read a selection, such as a fake written before voice commands.
    public func selection(token: ElementToken) async -> SelectionRead? { nil }
    public func holdsSelection(token: ElementToken) async -> Bool { false }
    public func select(_ range: Range<Int>, token: ElementToken) async -> Bool { false }
}

/// Where an AX call on one element runs. macOS answers a call on an element of the calling process in process, on the
/// calling thread, so a write to Halo's own text field from the AX queue edited AppKit views off the main thread and
/// trapped (QA round 1 F1: dictating into the library search field). Calls on Halo's own elements run on the main
/// thread; calls on other apps stay on the AX queue.
enum AXCallThread {
    /// Runs `body` on the main thread when `pid` is this process and the caller is not already on it, otherwise in
    /// place. The caller must never be a queue the main thread waits on.
    static func run<T>(pid: pid_t, own: pid_t = ProcessInfo.processInfo.processIdentifier, _ body: () -> T) -> T {
        guard pid == own, !Thread.isMainThread else { return body() }
        return DispatchQueue.main.sync(execute: body)
    }

    #if !HALO_APP_STORE
        /// The process that owns `element`, 0 (never this process) when its pid cannot be read.
        static func pid(of element: AXUIElement) -> pid_t {
            var pid: pid_t = 0
            return AXUIElementGetPid(element, &pid) == .success ? pid : 0
        }
    #endif
}

/// The token-to-element map of an accessibility client, bounded to the last `limit` elements (the oldest is evicted).
struct ElementTokens<Element> {
    let limit: Int
    let equal: (Element, Element) -> Bool
    private(set) var entries: [(token: ElementToken, element: Element)] = []
    private var nextToken: UInt64 = 1

    init(limit: Int, equal: @escaping (Element, Element) -> Bool) {
        self.limit = limit
        self.equal = equal
    }

    /// The token of an element equal to this one, or a new token.
    mutating func token(for element: Element) -> ElementToken {
        if let known = entries.first(where: { equal($0.element, element) }) { return known.token }
        let token = ElementToken(rawValue: nextToken)
        nextToken += 1
        entries.append((token, element))
        if entries.count > limit { entries.removeFirst() }
        return token
    }

    func element(for token: ElementToken) -> Element? {
        entries.first(where: { $0.token == token })?.element
    }
}

#if HALO_APP_STORE
    /// App Sandbox does not support the Accessibility API, so the store edition links none of it (add-macos-testflight D3):
    /// no focus read, read-back, context read or selection read. Callers take the paths they have for an app that does not
    /// answer.
    public actor LiveAccessibilityClient: AccessibilityClient {
        public init() {}
        public func focusedTarget(pid: pid_t) -> FocusRead { .unreadable }
        public func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) -> Bool {
            false
        }
        public func readBack(token: ElementToken) -> TextState? { nil }
        public func readRole(pid: pid_t) {}
        public func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) -> ContextRead
        {
            .empty
        }
        public func selectedText(token: ElementToken) -> String? { nil }
        public func selection(token: ElementToken) -> SelectionRead? { nil }
        public func select(_ range: Range<Int>, token: ElementToken) -> Bool { false }
        #if DEBUG
            public func writeToScratch(
                _ text: String, token: ElementToken, pid: pid_t, document: DebugScratchDocument
            ) -> DebugScratchWrite { .wrongTarget }
        #endif
    }
#else
    /// The live client (D2 "Swift 6 shapes"): an actor whose executor is its own serial queue, so
    /// AX IPC (up to the 0.25 s messaging timeout) never blocks the cooperative pool or the main
    /// thread. The token-to-element map is actor state, bounded to the last 32 elements.
    public actor LiveAccessibilityClient: AccessibilityClient {
        private static let mapLimit = 32
        private static let ancestorLimit = 8

        private let queue = DispatchSerialQueue(label: "io.github.camkeith.halo.ax")
        private var elements = ElementTokens<AXUIElement>(limit: mapLimit) { CFEqual($0, $1) }
        private let clock: any AXReaderClock = SystemAXReaderClock()
        /// Told the target pid and whether each AX call runs on the main thread, just before it runs (tests only).
        private let observeCall: (@Sendable (_ pid: pid_t, _ onMainThread: Bool) -> Void)?

        public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

        /// Sets the 0.25 s messaging timeout on the system-wide element, which applies to every
        /// element this process messages. Create one client per process.
        public init() {
            observeCall = nil
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        }

        /// A client that reports where each AX call runs, for tests that check Halo's own pid never reaches the AX queue.
        init(observeCall: @escaping @Sendable (_ pid: pid_t, _ onMainThread: Bool) -> Void) {
            self.observeCall = observeCall
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        }

        /// Every AX call of this client goes through here: on the main thread for Halo's own pid, else in place on the AX
        /// queue (`AXCallThread`, add-dictation D20).
        private nonisolated func onCallThread<T>(pid: pid_t, _ body: () -> T) -> T {
            AXCallThread.run(pid: pid) {
                observeCall?(pid, Thread.isMainThread)
                return body()
            }
        }

        /// One focus read before tokens are minted: the raw elements stay on the actor.
        private enum RawFocus {
            case failed(FocusRead)
            case focused(
                element: AXUIElement, window: AXUIElement?, role: String?, subrole: String?, settable: Bool, web: Bool)
        }

        public func focusedTarget(pid: pid_t) -> FocusRead {
            switch onCallThread(pid: pid, { readFocus(pid: pid) }) {
            case .failed(let read): return read
            case .focused(let element, let window, let role, let subrole, let settable, let web):
                return .focused(
                    FocusedElement(
                        token: token(for: element), window: window.map(token(for:)), role: role, subrole: subrole,
                        selectedTextSettable: settable, hasWebAreaAncestor: web))
            }
        }

        private nonisolated func readFocus(pid: pid_t) -> RawFocus {
            let app = AXUIElementCreateApplication(pid)
            var focused: CFTypeRef?
            switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) {
            case .success: break
            case .apiDisabled: return .failed(.apiDisabled)
            case .noValue, .attributeUnsupported: return .failed(.noFocusedElement)
            default: return .failed(.unreadable)
            }
            guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .failed(.noFocusedElement) }
            let element = focused as! AXUIElement
            var settable = DarwinBoolean(false)
            let settableStatus = AXUIElementIsAttributeSettable(
                element, kAXSelectedTextAttribute as CFString, &settable)
            return .focused(
                element: element, window: elementAttribute(element, kAXWindowAttribute),
                role: stringAttribute(element, kAXRoleAttribute),
                subrole: stringAttribute(element, kAXSubroleAttribute),
                settable: settableStatus == .success && settable.boolValue, web: hasWebAreaAncestor(element))
        }

        public func write(
            _ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool = { true }
        ) -> Bool {
            guard let element = element(for: token) else { return false }
            // `proceed` is read on the thread that writes, right before the write, so a cancel that the
            // main thread handles while an own-pid call waits for it is still honored.
            return onCallThread(pid: AXCallThread.pid(of: element)) {
                guard proceed() else { return false }
                return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
                    == .success
            }
        }

        #if DEBUG
            /// The ordinary writer trusts a captured token. The benchmark also verifies the exact
            /// document immediately before writing to that same element.
            public func writeToScratch(
                _ text: String, token: ElementToken, pid: pid_t, document: DebugScratchDocument
            ) -> DebugScratchWrite {
                guard let element = element(for: token) else { return .wrongTarget }
                let app = AXUIElementCreateApplication(pid)
                return document.writeIfFocused {
                    focusedDocument(of: element, app: app, pid: pid)
                } readBack: {
                    readBack(token: token)
                } stillFocused: {
                    guard let current = self.element(for: token) else { return false }
                    return hasFocus(current, app: AXUIElementCreateApplication(pid), pid: pid)
                } write: {
                    write(text, to: token)
                }
            }

            private func focusedDocument(of element: AXUIElement, app: AXUIElement, pid: pid_t) -> String? {
                var settable = DarwinBoolean(false)
                guard hasFocus(element, app: app, pid: pid),
                    stringAttribute(element, kAXRoleAttribute) == kAXTextAreaRole,
                    AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
                        == .success,
                    settable.boolValue, let window = elementAttribute(element, kAXWindowAttribute),
                    let focusedWindow = elementAttribute(app, kAXFocusedWindowAttribute), CFEqual(window, focusedWindow)
                else { return nil }
                return stringAttribute(window, kAXDocumentAttribute)
            }

            private func hasFocus(_ element: AXUIElement, app: AXUIElement, pid: pid_t) -> Bool {
                let system = AXUIElementCreateSystemWide()
                var focusedPID: pid_t = 0
                guard let focusedApp = elementAttribute(system, kAXFocusedApplicationAttribute),
                    AXUIElementGetPid(focusedApp, &focusedPID) == .success, focusedPID == pid,
                    let focused = elementAttribute(app, kAXFocusedUIElementAttribute)
                else { return false }
                return CFEqual(focused, element)
            }
        #endif

        public func readBack(token: ElementToken) -> TextState? {
            guard let element = element(for: token) else { return nil }
            return onCallThread(pid: AXCallThread.pid(of: element)) { readState(of: element) }
        }

        private nonisolated func readState(of element: AXUIElement) -> TextState? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
                let string = value as? String
            else { return nil }
            return TextState(value: string, caret: caret(of: element, textLength: string.utf16.count))
        }

        public func readRole(pid: pid_t) {
            _ = onCallThread(pid: pid) { stringAttribute(AXUIElementCreateApplication(pid), kAXRoleAttribute) }
        }

        public func selectedText(token: ElementToken) -> String? {
            guard let element = element(for: token) else { return nil }
            return onCallThread(pid: AXCallThread.pid(of: element)) {
                stringAttribute(element, kAXSelectedTextAttribute)
            }
        }

        /// The range first, so a selection over the limit is never copied out of the app; then the text, then where it
        /// is. Each call is bounded by the 0.25 s messaging timeout.
        public func selection(token: ElementToken) -> SelectionRead? {
            guard let element = element(for: token) else { return nil }
            return onCallThread(pid: AXCallThread.pid(of: element)) { readSelection(of: element) }
        }

        private nonisolated func readSelection(of element: AXUIElement) -> SelectionRead? {
            let range = selectedRange(of: element)
            let bounds = range.flatMap { bounds(of: $0, in: element) } ?? frame(of: element)
            // A UTF-16 unit is at least one UTF-8 byte, so a longer range is over the limit unread.
            if let range, range.count > SelectionRead.maximumBytes {
                return SelectionRead(text: "", isTooLong: true, range: range, bounds: bounds)
            }
            // Some text views answer the range but not the selected text: then the text in that range, which reads only
            // the selection too.
            guard
                let text = stringAttribute(element, kAXSelectedTextAttribute)
                    ?? range.flatMap({ string(in: $0, of: element) })
            else { return nil }
            guard text.utf8.count <= SelectionRead.maximumBytes else {
                return SelectionRead(text: "", isTooLong: true, range: range, bounds: bounds)
            }
            return SelectionRead(text: text, range: range, bounds: bounds)
        }

        /// WebKit and Chromium name a selection in a page by a pair of text markers, which have no public constants.
        public func holdsSelection(token: ElementToken) -> Bool {
            guard let element = element(for: token) else { return false }
            return onCallThread(pid: AXCallThread.pid(of: element)) {
                var markers: CFTypeRef?
                var length: CFTypeRef?
                guard
                    AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markers)
                        == .success, let markers,
                    AXUIElementCopyParameterizedAttributeValue(
                        element, "AXLengthForTextMarkerRange" as CFString, markers, &length) == .success
                else { return false }
                return (length as? Int ?? 0) > 0
            }
        }

        public func select(_ range: Range<Int>, token: ElementToken) -> Bool {
            guard let element = element(for: token), range.lowerBound >= 0 else { return false }
            var raw = CFRange(location: range.lowerBound, length: range.count)
            guard let value = AXValueCreate(.cfRange, &raw) else { return false }
            return onCallThread(pid: AXCallThread.pid(of: element)) {
                AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
            }
        }

        private nonisolated func selectedRange(of element: AXUIElement) -> Range<Int>? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success
            else { return nil }
            return AXTextRange.range(of: value)
        }

        private nonisolated func string(in range: Range<Int>, of element: AXUIElement) -> String? {
            var raw = CFRange(location: range.lowerBound, length: range.count)
            guard let parameter = AXValueCreate(.cfRange, &raw) else { return nil }
            var value: CFTypeRef?
            guard
                AXUIElementCopyParameterizedAttributeValue(
                    element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success
            else { return nil }
            return value as? String
        }

        private nonisolated func bounds(of range: Range<Int>, in element: AXUIElement) -> CGRect? {
            var raw = CFRange(location: range.lowerBound, length: range.count)
            guard let parameter = AXValueCreate(.cfRange, &raw) else { return nil }
            var value: CFTypeRef?
            guard
                AXUIElementCopyParameterizedAttributeValue(
                    element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &value) == .success
            else { return nil }
            return rect(value, .cgRect)
        }

        private nonisolated func frame(of element: AXUIElement) -> CGRect? {
            var position: CFTypeRef?
            var size: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
                AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
                let origin = rect(position, .cgPoint)?.origin, let extent = rect(size, .cgSize)?.size
            else { return nil }
            return CGRect(origin: origin, size: extent)
        }

        /// A point, size or rectangle out of an `AXValue`; nil for anything else or one that is not finite.
        private nonisolated func rect(_ value: CFTypeRef?, _ type: AXValueType) -> CGRect? {
            AXScreenRect.rect(of: value, type)
        }

        /// Runs the walker over raw elements; the walker sets the target and window timeouts back to 0 (the global
        /// timeout) when it ends, so insertion's later calls are unchanged.
        public func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) -> ContextRead
        {
            guard let target = element(for: token) else { return .empty }
            let window = window.flatMap(element(for:))
            let clock = clock
            return onCallThread(pid: AXCallThread.pid(of: target)) {
                ContextReadWalker.read(
                    target: AXContextNode(element: target), window: window.map(AXContextNode.init), options: options,
                    clock: clock)
            }
        }

        /// The end of the selection, nil for a range the app reported wrongly or one past the end of its text.
        private nonisolated func caret(of element: AXUIElement, textLength: Int) -> Int? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success
            else { return nil }
            return AXTextRange.range(of: value, textLength: textLength)?.upperBound
        }

        private nonisolated func hasWebAreaAncestor(_ element: AXUIElement) -> Bool {
            var current = element
            for _ in 0..<Self.ancestorLimit {
                guard let parent = elementAttribute(current, kAXParentAttribute) else { return false }
                if stringAttribute(parent, kAXRoleAttribute) == "AXWebArea" { return true }
                current = parent
            }
            return false
        }

        private nonisolated func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value as? String
        }

        private nonisolated func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
                let value, CFGetTypeID(value) == AXUIElementGetTypeID()
            else { return nil }
            return (value as! AXUIElement)
        }

        /// The token of an element `CFEqual` to this one, or a new token.
        private func token(for element: AXUIElement) -> ElementToken {
            elements.token(for: element)
        }

        private func element(for token: ElementToken) -> AXUIElement? {
            elements.element(for: token)
        }
    }
#endif
