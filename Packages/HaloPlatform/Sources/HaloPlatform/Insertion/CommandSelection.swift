import CoreGraphics

/// The text a voice command works on in another app (add-voice-commands D10): read once when the command begins, read
/// again just before Halo replaces it, and once more for Undo. With nothing selected it is the place for a draft. A refusal reads no text: the checks that refuse come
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
        /// No focused element, or it did not answer, or it holds a selection that Halo cannot read.
        case unreadable
        /// The selection is over `SelectionRead.maximumBytes`.
        case tooLong
        /// Nothing is selected, and the focus is on no text field that could take a draft, such as a page being read.
        case noTextField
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
        /// A field Halo can work in, with nothing selected, or only spaces, which `text` holds: a draft goes there.
        case empty(Proof)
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
        guard let read = await accessibility.selection(token: element.token) else {
            // A page or a message being read never answers, so it is asked only whether something is selected.
            if isTextField(element) { return .refused(.unreadable) }
            return .refused(await accessibility.holdsSelection(token: element.token) ? .unreadable : .noTextField)
        }
        guard !read.isTooLong else { return .refused(.tooLong) }
        let proof = Proof(target: target, text: read.text, range: read.range, bounds: read.bounds)
        guard isBlank(read.text) else { return .selected(proof) }
        return isTextField(element) ? .empty(proof) : .refused(.noTextField)
    }

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    /// Stricter than `InsertionTarget.hasTextField`, for which all web content is text: a link or a row in a page takes
    /// no draft.
    private static func isTextField(_ element: FocusedElement) -> Bool {
        element.role.map(InsertionTarget.textRoles.contains) ?? false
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

    /// Just before Halo inserts a draft: the same field, by `recheck`'s rule, with still nothing selected in it. The
    /// cursor may have moved since the command began, and the draft goes where it is now, so the fresh proof says
    /// where Undo finds it. Nil for another field, or when text is selected there: a draft never replaces text. In web
    /// content no selected text tells two fields of one window apart, so a rebuilt element must be of the same kind: a
    /// draft for a message body never lands in the subject line.
    @MainActor public static func caret(
        _ proof: Proof, app: FrontmostApp?, accessibility: any AccessibilityClient,
        typingAllowed: @MainActor (FrontmostApp) -> Bool, ownWindow: OwnWindowText = .live
    ) async -> Proof? {
        guard let fresh = await sameField(proof, app: app, accessibility, typingAllowed, ownWindow),
            let element = fresh.element, let before = proof.target.element,
            element.token == before.token || (element.role == before.role && element.subrole == before.subrole),
            let read = await accessibility.selection(token: element.token), !read.isTooLong, isBlank(read.text)
        else { return nil }
        return Proof(target: fresh, text: read.text, range: read.range, bounds: read.bounds)
    }

    /// Undo: in the same field, checks that the field still holds the `inserted` text Halo wrote at `location`, and
    /// only then selects it and confirms that the selection reads as Halo's text. The fresh target with that text
    /// selected, or nil when anything differs. A field whose text cannot be read is never selected, so a failed Undo
    /// does not even move the selection there.
    @MainActor public static func reselect(
        _ inserted: String, at location: Int, in proof: Proof, app: FrontmostApp?,
        accessibility: any AccessibilityClient, typingAllowed: @MainActor (FrontmostApp) -> Bool,
        ownWindow: OwnWindowText = .live
    ) async -> InsertionTarget? {
        guard let range = AXTextRange.range(location: location, length: inserted.utf16.count), !inserted.isEmpty,
            let fresh = await sameField(proof, app: app, accessibility, typingAllowed, ownWindow),
            let token = fresh.element?.token, let field = await accessibility.readBack(token: token),
            holds(field.value, inserted, at: range), await accessibility.select(range, token: token),
            let read = await accessibility.selection(token: token), !read.isTooLong, read.text == inserted,
            read.range.map({ $0 == range }) ?? true
        else { return nil }
        return fresh
    }

    /// Whether `value` holds `text` at the UTF-16 `range`.
    static func holds(_ value: String, _ text: String, at range: Range<Int>) -> Bool {
        let units = value.utf16
        guard range.upperBound <= units.count else { return false }
        let start = units.index(units.startIndex, offsetBy: range.lowerBound)
        let end = units.index(start, offsetBy: range.count)
        return units[start..<end].elementsEqual(text.utf16)
    }

    /// A field the command must not read, decided from the focus read alone.
    @MainActor private static func refusal(_ target: InsertionTarget) -> Reason? {
        if target.isSecure { return .secure }
        if target.appClass == .terminal { return .terminal }
        // The page itself has the focus while it is read, and has no page above it.
        if let bundleID = target.app.bundleID, DictationController.browserBundleIDs.contains(bundleID),
            target.element?.hasWebAreaAncestor != true, target.element?.role != "AXWebArea"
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
