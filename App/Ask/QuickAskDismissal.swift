import Foundation
import HaloUI

/// Quick Ask's dismissal rules (add-ask D12), kept free of AppKit state so they are tested on their own: the
/// summon toggle and the idle reset, the outside click (a press waits for its release so a Finder drag can still
/// drop into the panel), the dictation and sheet exceptions, and the first-summons placeholder.
struct QuickAskDismissal {
    enum Summon: Equatable {
        /// The panel is key: the chord hides it and keeps the draft.
        case hide
        /// Show the panel on the current chat (or the empty composer).
        case show
        /// Hidden past Start a new chat after: ask whether the old chat still has a reply pending first.
        case checkIdleReset
    }

    static func summon(
        isPresented: Bool, isKey: Bool, hasChat: Bool, hiddenFor: Duration?, timeout: AskSettingsView.IdleTimeout
    ) -> Summon {
        if isPresented && isKey { return .hide }
        guard timeout != .never, !isPresented, hasChat, let hiddenFor, hiddenFor >= .seconds(timeout.rawValue * 60)
        else { return .show }
        return .checkIdleReset
    }

    /// After the idle check: a fresh composer only when the old chat is settled and the draft can move. The draft,
    /// its cards and Look in stay in the composer; the old chat stays in the library.
    static func startsFreshChat(pendingReply: Bool, canMoveDraft: Bool, sheetOpen: Bool) -> Bool {
        !pendingReply && canMoveDraft && !sheetOpen
    }

    /// The composer placeholder that teaches Esc on the first three summons of an empty Quick Ask.
    static func placeholder(summons: Int, hasChat: Bool) -> String? {
        !hasChat && summons <= 3 ? "Ask Halo. Esc hides this and keeps your draft." : nil
    }

    enum Press: Equatable { case leftDown, leftUp, rightDown, rightUp }

    /// The release that would complete an outside click, if a press outside started one.
    private(set) var awaitingRelease: Press?

    /// Observes one mouse event while the panel shows; true when it completes an outside click that hides it.
    /// A press inside (the panel or a child preview), during composer dictation or with a sheet attached never
    /// dismisses, and a press that becomes a drag into the panel ends inside.
    mutating func observe(_ press: Press, inside: Bool, dictating: Bool, sheetOpen: Bool) -> Bool {
        let canDismiss = !inside && !dictating && !sheetOpen
        switch press {
        case .leftDown, .rightDown:
            awaitingRelease = canDismiss ? (press == .leftDown ? .leftUp : .rightUp) : nil
            return false
        case .leftUp, .rightUp:
            guard awaitingRelease == press else { return false }
            awaitingRelease = nil
            return canDismiss
        }
    }

    mutating func reset() { awaitingRelease = nil }
}
