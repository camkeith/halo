import CoreGraphics

/// The text a voice command works on in another app (add-voice-commands D10): read once when the command begins, read
/// again just before Halo replaces it, and once more for Undo. A refusal reads no text: the checks that refuse come
/// before the selection read, and those before the focus read make no AX call at all. Nothing here is logged.
public enum CommandSelection {
    /// Why a command does not work on this field.
    public enum Reason: String, Sendable, Equatable {
        /// A password field.
        case secure
        case terminal
        /// A browser's own address or search field, outside any web page.
        case browserChrome
        /// Halo may not control this app (D8), or the Accessibility API is off.
        case notAllowed
        /// No focused element, or it did not answer, or it has no selected text to read.
        case unreadable
        /// The selection is over `SelectionRead.maximumBytes`.
        case tooLong
    }

    /// What the command read, and from where. Held in memory only, for as long as the panel or its Undo.
    public struct Proof: Sendable, Equatable {
        public var target: InsertionTarget
        public var text: String
        /// UTF-16 units in the field, nil when the field has no selected range.
        public var range: Range<Int>?
        /// In AX coordinates (top left of the main display), nil when unknown.
        public var bounds: CGRect?

        public init(target: InsertionTarget, text: String, range: Range<Int>?, bounds: CGRect?) {
            self.target = target
            self.text = text
            self.range = range
            self.bounds = bounds
        }
    }

    public enum Result: Sendable, Equatable {
        case selected(Proof)
        /// A field Halo could work in, with nothing selected (or only spaces).
        case empty(InsertionTarget)
        case refused(Reason)
    }

    /// Reads the selection of `app`'s focused element. `typingAllowed` is the dictation's own permission check, so a
    /// command needs the permission that typing needs.
    @MainActor public static func read(
        app: FrontmostApp, accessibility: any AccessibilityClient,
        typingAllowed: @MainActor (FrontmostApp) -> Bool, ownWindow: OwnWindowText = .live
    ) async -> Result {
        // Halo's own fields are never read through AX; the note path handles a note.
        guard app.pid != ownWindow.pid else { return .refused(.unreadable) }
        guard typingAllowed(app) else { return .refused(.notAllowed) }
        if let bundleID = app.bundleID, AppClass.terminalBundleIDs.contains(bundleID) { return .refused(.terminal) }
        let target = await InsertionTarget.capture(
            app: app, readFocus: true, accessibility: accessibility, ownWindow: ownWindow)
        let element: FocusedElement
        switch target.focus {
        case .apiDisabled: return .refused(.notAllowed)
        case .noFocusedElement, .unreadable: return .refused(.unreadable)
        case .focused(let focused): element = focused
        }
        if let reason = refusal(target) { return .refused(reason) }
        guard let read = await accessibility.selection(token: element.token) else { return .refused(.unreadable) }
        guard !read.isTooLong else { return .refused(.tooLong) }
        guard !read.text.allSatisfy(\.isWhitespace) else { return .empty(target) }
        return .selected(Proof(target: target, text: read.text, range: read.range, bounds: read.bounds))
    }

    /// Just before Halo replaces the text: the same app is in front, still allowed, and its focused field is the one
    /// that was read (by D7's rule: the same window for web content, whose elements are rebuilt, else the same
    /// element), and its selection still reads the same. The fresh target, for `TextInserter.insert`, or nil.
    @MainActor public static func recheck(
        _ proof: Proof, app: FrontmostApp?, accessibility: any AccessibilityClient,
        typingAllowed: @MainActor (FrontmostApp) -> Bool, ownWindow: OwnWindowText = .live
    ) async -> InsertionTarget? {
        guard let fresh = await sameField(proof, app: app, accessibility, typingAllowed, ownWindow),
            let token = fresh.element?.token, let read = await accessibility.selection(token: token),
            !read.isTooLong, read.text == proof.text, read.range == proof.range
        else { return nil }
        return fresh
    }

    /// Undo: in the same field, selects the `inserted` text Halo wrote at `location` and confirms that it still reads
    /// as Halo's text. The fresh target with that text selected, or nil when anything differs.
    @MainActor public static func reselect(
        _ inserted: String, at location: Int, in proof: Proof, app: FrontmostApp?,
        accessibility: any AccessibilityClient, typingAllowed: @MainActor (FrontmostApp) -> Bool,
        ownWindow: OwnWindowText = .live
    ) async -> InsertionTarget? {
        guard let range = AXTextRange.range(location: location, length: inserted.utf16.count), !inserted.isEmpty,
            let fresh = await sameField(proof, app: app, accessibility, typingAllowed, ownWindow),
            let token = fresh.element?.token, await accessibility.select(range, token: token),
            let read = await accessibility.selection(token: token), !read.isTooLong, read.text == inserted,
            read.range.map({ $0 == range }) ?? true
        else { return nil }
        return fresh
    }

    /// A field the command must not read, decided from the focus read alone.
    @MainActor private static func refusal(_ target: InsertionTarget) -> Reason? {
        if target.isSecure { return .secure }
        if target.appClass == .terminal { return .terminal }
        if let bundleID = target.app.bundleID, DictationController.browserBundleIDs.contains(bundleID),
            target.element?.hasWebAreaAncestor != true
        {
            return .browserChrome
        }
        return nil
    }

    /// The field that was read, read again: nil when another app is in front, the permission went, it became a field
    /// Halo does not read, or it is another field.
    @MainActor private static func sameField(
        _ proof: Proof, app: FrontmostApp?, _ accessibility: any AccessibilityClient,
        _ typingAllowed: @MainActor (FrontmostApp) -> Bool, _ ownWindow: OwnWindowText
    ) async -> InsertionTarget? {
        let before = proof.target
        guard let app, app.pid == before.app.pid, app.pid != ownWindow.pid, typingAllowed(app),
            let element = before.element
        else { return nil }
        let fresh = await InsertionTarget.capture(
            app: app, readFocus: true, accessibility: accessibility, ownWindow: ownWindow)
        guard let now = fresh.element, refusal(fresh) == nil else { return nil }
        switch before.appClass {
        case .web, .chromium:
            // Web content rebuilds its elements in place; a window that cannot be read proves nothing.
            guard let window = element.window, window == now.window else { return nil }
        case .native, .terminal, .other:
            guard element.token == now.token else { return nil }
        }
        return fresh
    }
}
