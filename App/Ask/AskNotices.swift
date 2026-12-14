import AppKit
import HaloUI
import Observation

/// Session-only state for finished replies (add-ask D25). A reply that finishes out of sight marks its chat unread
/// and posts one app toast through `NoticeCenter`, which shows it in Halo's key window or the passive toast panel and
/// cues the notch; there is no status menu row. The toast's words are fixed text, never the chat's title or reply.
@Observable final class AskNotices {
    struct Visibility {
        var mainIsActiveAndKey = false
        var mainChat: String?
        var quickChat: String?
    }

    /// What a toast says (fixed text only).
    enum Outcome: Equatable {
        case ready, failed

        var title: String {
            switch self {
            case .ready: "Answer ready"
            case .failed: "Ask could not finish a reply"
            }
        }
    }

    /// The toast posted for a chat, by its coalescing key.
    struct Posted: Equatable {
        let chatID: String
        let outcome: Outcome
        var key: String { AskNotices.toastKey(chatID) }
    }

    static func toastKey(_ chatID: String) -> String { "ask.answer.\(chatID)" }

    private(set) var unread: Set<String> = []
    /// The live toasts, by chat.
    private(set) var posted: [String: Posted] = [:]
    /// The newest live toast.
    private(set) var notice: Posted?
    private var quickChats: Set<String> = []
    private let visibility: () -> Visibility
    private let openChat: (String, Bool) -> Bool
    private let post: (NoticeCenter.FeatureToast) -> Bool
    private let retire: (String) -> Void

    init(
        visibility: @escaping () -> Visibility, openChat: @escaping (String, Bool) -> Bool,
        post: @escaping (NoticeCenter.FeatureToast) -> Bool = { _ in false },
        retire: @escaping (String) -> Void = { _ in }
    ) {
        self.visibility = visibility
        self.openChat = openChat
        self.post = post
        self.retire = retire
    }

    /// A reply was saved. The title is the chat's and is never shown in the toast.
    func completed(chatID: String, title _: String) { finished(chatID, .ready) }

    /// A reply ended with a failure the chat shows (no model, memory, service quit); the toast says only that.
    func failed(chatID: String) { finished(chatID, .failed) }

    private func finished(_ chatID: String, _ outcome: Outcome) {
        let visible = visibility()
        guard !(visible.mainIsActiveAndKey && visible.mainChat == chatID), visible.quickChat != chatID else {
            markSeen(chatID)
            return
        }
        unread.insert(chatID)
        let entry = Posted(chatID: chatID, outcome: outcome)
        let toast = NoticeCenter.FeatureToast(
            key: entry.key, title: outcome.title, role: outcome == .ready ? .info : .warning,
            primary: .init("Open", hint: "Opens the chat.") { [weak self] in self?.open(chatID) ?? false })
        // Recorded even without a presenter (a test host), so unread and Open behave the same.
        _ = post(toast)
        posted[chatID] = entry
        notice = entry
    }

    func movedToMain(_ chatID: String) { quickChats.remove(chatID) }

    func quickOpened(_ chatID: String) { quickChats.insert(chatID) }

    func chatDeleted(_ chatID: String) {
        quickChats.remove(chatID)
        markSeen(chatID)
    }

    /// The chat moved to Trash: its toast goes (Open would find nothing), and its unread dot stays for an Undo.
    func chatTrashed(_ chatID: String) { retireToast(chatID) }

    /// Settings › Ask › Delete All Chats…: every toast goes, and after an erase every unread dot too.
    func allChatsRemoved(erased: Bool) {
        for id in posted.keys { retireToast(id) }
        if erased {
            unread.removeAll()
            quickChats.removeAll()
        }
    }

    func refreshVisibility() {
        let visible = visibility()
        if visible.mainIsActiveAndKey, let chatID = visible.mainChat {
            movedToMain(chatID)
            markSeen(chatID)
        }
        if let chatID = visible.quickChat { markSeen(chatID) }
    }

    /// The toast's Open: the chat where it was last shown (Quick Ask or the main window). False leaves the toast.
    @discardableResult func open(_ chatID: String) -> Bool {
        guard openChat(chatID, quickChats.contains(chatID)) else { return false }
        markSeen(chatID)
        return true
    }

    @discardableResult func open(_ entry: Posted) -> Bool { open(entry.chatID) }

    private func markSeen(_ chatID: String) {
        unread.remove(chatID)
        retireToast(chatID)
    }

    private func retireToast(_ chatID: String) {
        if let entry = posted.removeValue(forKey: chatID) { retire(entry.key) }
        if notice?.chatID == chatID { notice = nil }
    }
}
