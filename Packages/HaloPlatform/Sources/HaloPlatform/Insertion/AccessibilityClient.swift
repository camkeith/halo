import ApplicationServices
import Dispatch
import Foundation
import HaloCore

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
    /// The one caret context read (add-dictation-cleanup D5): at most 16 UTF-16 units before the caret and 8 after
    /// it. Nil on any error, an unknown token or a non-empty selection. Held in memory only and never logged.
    func caretContext(token: ElementToken) async -> CaretContext?
}

/// The live client (D2 "Swift 6 shapes"): an actor whose executor is its own serial queue, so
/// AX IPC (up to the 0.25 s messaging timeout) never blocks the cooperative pool or the main
/// thread. The token-to-element map is actor state, bounded to the last 32 elements.
public actor LiveAccessibilityClient: AccessibilityClient {
    private static let mapLimit = 32
    private static let ancestorLimit = 8

    private let queue = DispatchSerialQueue(label: "io.github.camkeith.halo.ax")
    private var elements: [(token: ElementToken, element: AXUIElement)] = []
    private var nextToken: UInt64 = 1

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Sets the 0.25 s messaging timeout on the system-wide element, which applies to every
    /// element this process messages. Create one client per process.
    public init() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
    }

    public func focusedTarget(pid: pid_t) -> FocusRead {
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
    ) -> Bool {
        guard proceed() else { return false }
        guard let element = element(for: token) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    public func readBack(token: ElementToken) -> TextState? {
        guard let element = element(for: token) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
            let string = value as? String
        else { return nil }
        return TextState(value: string, caret: caret(of: element))
    }

    public func readRole(pid: pid_t) {
        _ = stringAttribute(AXUIElementCreateApplication(pid), kAXRoleAttribute)
    }

    public func caretContext(token: ElementToken) -> CaretContext? {
        guard let element = element(for: token) else { return nil }
        // 100 ms for these reads only; 0 puts the element back on the system-wide timeout.
        AXUIElementSetMessagingTimeout(element, 0.1)
        defer { AXUIElementSetMessagingTimeout(element, 0) }
        guard let selection = selectedRange(of: element),
            let length = integerAttribute(element, kAXNumberOfCharactersAttribute),
            let ranges = CaretContext.ranges(selection: selection, length: length),
            let before = units(of: element, in: ranges.before),
            let after = units(of: element, in: ranges.after)
        else { return nil }
        return CaretContext(
            before: CaretContext.beforeText(before), after: CaretContext.afterText(after),
            elementToken: String(token.rawValue))
    }

    private func selectedRange(of element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private func integerAttribute(_ element: AXUIElement, _ name: String) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.intValue
    }

    /// The UTF-16 units of `range`, read as a `CFString` so a split surrogate stays visible to the caller.
    private func units(of element: AXUIElement, in range: CFRange) -> [UInt16]? {
        guard range.length > 0 else { return [] }
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success,
            let value, CFGetTypeID(value) == CFStringGetTypeID()
        else { return nil }
        let string = value as! CFString
        var units = [UInt16](repeating: 0, count: CFStringGetLength(string))
        CFStringGetCharacters(string, CFRange(location: 0, length: units.count), &units)
        return units
    }

    private func caret(of element: AXUIElement) -> Int? {
        selectedRange(of: element).map { $0.location + $0.length }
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
        if let known = elements.first(where: { CFEqual($0.element, element) }) { return known.token }
        let token = ElementToken(rawValue: nextToken)
        nextToken += 1
        elements.append((token, element))
        if elements.count > Self.mapLimit { elements.removeFirst() }
        return token
    }

    private func element(for token: ElementToken) -> AXUIElement? {
        elements.first(where: { $0.token == token })?.element
    }
}
