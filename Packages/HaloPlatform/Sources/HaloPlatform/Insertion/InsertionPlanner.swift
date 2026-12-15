import CoreGraphics

/// How one transcript reaches the target (add-dictation design.md D8). `code` is the value of
/// the `route=` field in the `dictation done` log line (D15).
public indirect enum Route: Sendable, Equatable {
    /// A focused secure field: nothing is inserted or copied (`notInserted(.secureField)`).
    case refused
    /// The words go on the clipboard only (`copiedInstead(reason)`).
    case clipboardOnly(CopyReason)
    /// Set `kAXSelectedTextAttribute`; when the value did not change, take `fallback`.
    case axWrite(fallback: Route)
    /// Command-V with the key code that types "v" with Command in the current layout.
    case paste(keyCode: CGKeyCode)
    /// Post the text as Unicode key events.
    case typing
    /// Halo's own focused text view took the words in process (`TextInserter.ownTarget`,
    /// add-notes-editor D8). The planner never returns it.
    case inProcess
    /// Halo's own window: the text view's own insertion on the main actor, never AX or keys (`OwnWindowText`).
    case ownWindow

    public var code: String {
        switch self {
        case .refused: "refused"
        case .clipboardOnly: "clipboardOnly"
        case .axWrite: "axWrite"
        case .paste: "paste"
        case .typing: "typing"
        case .inProcess: "inProcess"
        case .ownWindow: "ownWindow"
        }
    }
}

/// The pure D8 route table.
public enum InsertionPlanner {
    /// What the planner knows about the focused element at insertion time.
    public enum Target: Sendable, Equatable {
        /// An AX call returned `kAXErrorAPIDisabled`.
        case apiDisabled
        /// AX is readable and no element has focus.
        case noFocusedElement
        /// A focused element of `appClass`; `secure` when its subrole is `AXSecureTextField`.
        case focused(AppClass, secure: Bool)
    }

    /// The D8 table, in order.
    /// - Parameters:
    ///   - target: the focused element at insertion time.
    ///   - scope: the control scope.
    ///   - trusted: under `chosenAppsOnly`, whether the target app is trusted
    ///     (`ControlPermission.trusted(forBundleID:)`); ignored otherwise.
    ///   - pasteKey: the Command-V key code for the current layout, nil when no key types "v".
    ///   - inputMode: the current input source is an input mode (`kTISTypeKeyboardInputMode`).
    public static func route(
        target: Target,
        scope: ControlScope,
        trusted: Bool,
        pasteKey: CGKeyCode?,
        inputMode: Bool
    ) -> Route {
        if case .focused(_, secure: true) = target { return .refused }
        if scope == .notGranted { return .clipboardOnly(.typingOff) }
        if scope == .chosenAppsOnly && !trusted { return .clipboardOnly(.appNotAllowed) }
        let appClass: AppClass
        switch target {
        case .apiDisabled: return .clipboardOnly(.appNotAllowed)
        case .noFocusedElement: return .clipboardOnly(.noTextField)
        case .focused(let focusedClass, _): appClass = focusedClass
        }
        let keyed = keyedRoute(appClass: appClass, pasteKey: pasteKey, inputMode: inputMode)
        return appClass == .native ? .axWrite(fallback: keyed) : keyed
    }

    /// The rows after the AX write: paste, typing, then clipboard only.
    private static func keyedRoute(appClass: AppClass, pasteKey: CGKeyCode?, inputMode: Bool) -> Route {
        if let pasteKey { return .paste(keyCode: pasteKey) }
        if appClass != .terminal && !inputMode { return .typing }
        return .clipboardOnly(.couldNotType)
    }
}
