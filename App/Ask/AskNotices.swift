import AppKit
import Observation

/// Session-only state for completed answers. Visibility is sampled when the runner commits a successful reply.
@Observable final class AskNotices {
    enum Destination: Equatable {
        case mainWindow, island, floatingBar
    }

    struct Visibility {
        var mainIsActiveAndKey = false
        var mainChat: String?
        var quickChat: String?
        var usesIsland = false

        var destination: Destination {
            if mainIsActiveAndKey { return .mainWindow }
            return usesIsland ? .island : .floatingBar
        }
    }

    struct Notice: Equatable {
        let id = UUID()
        let chatID: String
        let title: String
        let destination: Destination
        var message: String { "Answer ready in \(title)" }
    }

    private(set) var unread: Set<String> = []
    private(set) var notice: Notice?
    private var quickChats: Set<String> = []
    private let visibility: () -> Visibility
    private let openChat: (String, Bool) -> Bool

    init(visibility: @escaping () -> Visibility, openChat: @escaping (String, Bool) -> Bool) {
        self.visibility = visibility
        self.openChat = openChat
    }

    func completed(chatID: String, title: String) {
        let visible = visibility()
        guard !(visible.mainIsActiveAndKey && visible.mainChat == chatID), visible.quickChat != chatID else {
            markSeen(chatID)
            return
        }
        unread.insert(chatID)
        let destination = visible.destination
        notice = Notice(chatID: chatID, title: title, destination: destination)
        if destination == .mainWindow {
            NSAccessibility.post(
                element: NSApplication.shared, notification: .announcementRequested,
                userInfo: [.announcement: "Answer ready", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    func movedToMain(_ chatID: String) { quickChats.remove(chatID) }

    func quickOpened(_ chatID: String) { quickChats.insert(chatID) }

    func chatDeleted(_ chatID: String) {
        quickChats.remove(chatID)
        markSeen(chatID)
    }

    func refreshVisibility() {
        let visible = visibility()
        if visible.mainIsActiveAndKey, let chatID = visible.mainChat {
            movedToMain(chatID)
            markSeen(chatID)
        }
        if let chatID = visible.quickChat { markSeen(chatID) }
    }

    func open(_ notice: Notice) {
        guard self.notice == notice, openChat(notice.chatID, quickChats.contains(notice.chatID)) else { return }
        markSeen(notice.chatID)
    }

    private func markSeen(_ chatID: String) {
        unread.remove(chatID)
        if notice?.chatID == chatID { notice = nil }
    }
}
