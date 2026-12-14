import ApplicationServices
import Dispatch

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

/// The AX calls insertion makes (D8). Every call runs on one dedicated queue, never on the
/// main thread; elements stay inside the client and callers hold `ElementToken`s.
public protocol AccessibilityClient: Sendable {
    /// The focused element of the app with this pid, read from the app's element.
    func focusedTarget(pid: pid_t) async -> FocusRead
    /// Sets `kAXSelectedTextAttribute` when `proceed` is still true. False when it is not, the call
    /// failed, or the token is unknown. The AX queue reads `proceed` before it sets the attribute,
    /// so a cancel that arrives while this call is already awaited does not write.
    func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool
    /// The element's string value and caret; nil when it exposes no readable string value.
    func readBack(token: ElementToken) async -> TextState?
    /// Reads the app element's `AXRole` once, which makes Chromium and Electron build their
    /// AX tree. Sets no attribute.
    func readRole(pid: pid_t) async
    /// The one context read of a dictation (add-personalization D8): one job on the AX queue, bounded by
    /// `ContextReadWalker`. Empty when the token is unknown. Mints no tokens.
    func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead
    /// The element's `kAXSelectedTextAttribute`, for Teach Halo (add-personalization D13): one user-initiated read
    /// outside any dictation. Nil when the token is unknown or the attribute cannot be read.
    func selectedText(token: ElementToken) async -> String?
}

/// The token-to-element map of an accessibility client, bounded to the last `limit` elements (the oldest is evicted).
struct ElementTokens<Element> {
    let limit: Int
    let equal: (Element, Element) -> Bool
    private(set) var entries: [(token: ElementToken, element: Element)] = []
    private var nextToken: UInt64 = 1

    init(limit: Int, firstToken: UInt64 = 1, equal: @escaping (Element, Element) -> Bool) {
        self.limit = limit
        self.equal = equal
        nextToken = firstToken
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

/// The live client (D2 "Swift 6 shapes"): an actor whose executor is its own serial queue, so
/// AX IPC (up to the 0.25 s messaging timeout) never blocks the cooperative pool or the main
/// thread. The token-to-element map is actor state, bounded to the last 32 elements.
///
/// Halo's own windows get no AX call: AX runs a call to Halo's own pid in process on this queue, and AppKit must
/// not edit its views off the main thread. Their focused text view is read and written on the main actor through
/// `OwnTextAccess`, under tokens from a range the AX map never reaches.
public actor LiveAccessibilityClient: AccessibilityClient {
    private static let mapLimit = 32
    private static let ancestorLimit = 8
    private static let ownFirstToken: UInt64 = 1 << 63

    private let queue = DispatchSerialQueue(label: "io.github.camkeith.halo.ax")
    private var elements = ElementTokens<AXUIElement>(limit: mapLimit) { CFEqual($0, $1) }
    private var ownElements = ElementTokens<ObjectIdentifier>(limit: mapLimit, firstToken: ownFirstToken) { $0 == $1 }
    private let clock: any AXReaderClock = SystemAXReaderClock()
    private let ownPID: pid_t
    private let ownText: any OwnTextAccess

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Sets the 0.25 s messaging timeout on the system-wide element, which applies to every
    /// element this process messages. Create one client per process.
    /// - Parameters:
    ///   - ownPID: Halo's own pid, whose windows are reached through `ownText` and never through AX.
    ///   - ownText: reads and writes Halo's own focused text view on the main actor.
    public init(ownPID: pid_t = getpid(), ownText: any OwnTextAccess = AppKitOwnText()) {
        self.ownPID = ownPID
        self.ownText = ownText
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
    }

    public func focusedTarget(pid: pid_t) async -> FocusRead {
        guard pid != ownPID else { return await ownFocusedTarget() }
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) {
        case .success: break
        case .apiDisabled: return .apiDisabled
        case .noValue, .attributeUnsupported: return .noFocusedElement
        default: return .unreadable
        }
        guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .noFocusedElement }
        let element = focused as! AXUIElement
        var settable = DarwinBoolean(false)
        let settableStatus = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
        return .focused(
            FocusedElement(
                token: token(for: element),
                window: elementAttribute(element, kAXWindowAttribute).map(token(for:)),
                role: stringAttribute(element, kAXRoleAttribute),
                subrole: stringAttribute(element, kAXSubroleAttribute),
                selectedTextSettable: settableStatus == .success && settable.boolValue,
                hasWebAreaAncestor: hasWebAreaAncestor(element)))
    }

    public func write(
        _ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool = { true }
    ) async -> Bool {
        if let id = ownElements.element(for: token) {
            let ownText = ownText
            return await MainActor.run { proceed() && ownText.insert(text, into: id) }
        }
        return axWrite(text, to: token, proceed: proceed)
    }

    private func axWrite(_ text: String, to token: ElementToken, proceed: () -> Bool) -> Bool {
        guard proceed() else { return false }
        guard let element = element(for: token) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    /// Halo's own focused text view as a focused element; no focused element when the first responder is not an
    /// editable text view.
    private func ownFocusedTarget() async -> FocusRead {
        let ownText = ownText
        guard let field = await MainActor.run(body: { ownText.focusedField() }) else { return .noFocusedElement }
        let token = ownElements.token(for: field.id)
        var window: ElementToken?
        if let id = field.window { window = ownElements.token(for: id) }
        return .focused(
            FocusedElement(
                token: token, window: window, role: field.role, subrole: field.isSecure ? "AXSecureTextField" : nil,
                selectedTextSettable: true,
                hasWebAreaAncestor: false))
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
                axReadBack(token: token)
            } stillFocused: {
                guard let current = self.element(for: token) else { return false }
                return hasFocus(current, app: AXUIElementCreateApplication(pid), pid: pid)
            } write: {
                axWrite(text, to: token) { true }
            }
        }

        private func focusedDocument(of element: AXUIElement, app: AXUIElement, pid: pid_t) -> String? {
            var settable = DarwinBoolean(false)
            guard hasFocus(element, app: app, pid: pid),
                stringAttribute(element, kAXRoleAttribute) == kAXTextAreaRole,
                AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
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

    public func readBack(token: ElementToken) async -> TextState? {
        if let id = ownElements.element(for: token) {
            let ownText = ownText
            return await MainActor.run { ownText.state(of: id) }
        }
        return axReadBack(token: token)
    }

    private func axReadBack(token: ElementToken) -> TextState? {
        guard let element = element(for: token) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
            let string = value as? String
        else { return nil }
        return TextState(value: string, caret: caret(of: element))
    }

    public func readRole(pid: pid_t) {
        guard pid != ownPID else { return }
        _ = stringAttribute(AXUIElementCreateApplication(pid), kAXRoleAttribute)
    }

    public func selectedText(token: ElementToken) -> String? {
        guard let element = element(for: token) else { return nil }
        return stringAttribute(element, kAXSelectedTextAttribute)
    }

    /// Runs the walker over raw elements; the walker sets the target and window timeouts back to 0 (the global
    /// timeout) when it ends, so insertion's later calls are unchanged.
    public func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) -> ContextRead {
        guard let target = element(for: token) else { return .empty }
        return ContextReadWalker.read(
            target: AXContextNode(element: target), window: window.flatMap(element(for:)).map(AXContextNode.init),
            options: options, clock: clock)
    }

    private func caret(of element: AXUIElement) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range.location + range.length
    }

    private func hasWebAreaAncestor(_ element: AXUIElement) -> Bool {
        var current = element
        for _ in 0..<Self.ancestorLimit {
            guard let parent = elementAttribute(current, kAXParentAttribute) else { return false }
            if stringAttribute(parent, kAXRoleAttribute) == "AXWebArea" { return true }
            current = parent
        }
        return false
    }

    private func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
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
