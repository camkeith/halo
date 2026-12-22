import AppKit
import Foundation

/// Everything the composer draws, as HaloUI-local values (add-ask D1): the App maps its HaloCore state into this.
public struct AskComposerState: Equatable {
    public enum Host: Equatable, Sendable {
        /// The Ask section (and the inline editor's composer): 10 line cap, the composer's own shadow.
        case main
        /// The Quick Ask panel: 6 line cap, the panel's window shadow.
        case quickAsk
    }

    /// Send and Stop are one element whose glyph and label change (composer spec 5.6, 12.1).
    public enum SendSlot: Equatable, Sendable {
        case send
        case sendAsNewVersion
        case stop
    }

    public enum Mic: Equatable {
        case idle
        /// Dictating into the field: the live capsule draws the bar's hourglass model. `timer` joins after 5 s.
        case live(FloatingBarModel, timer: String?, value: String)
    }

    public struct Notice: Equatable, Sendable {
        public enum Tone: Equatable, Sendable { case info, warning, error }
        public var tone: Tone
        public var text: String
        /// What else the action deletes, when the owner can keep it.
        public var box: AskMemoryCard.Box?
        public var actionTitle: String?

        public init(
            tone: Tone = .info, text: String, box: AskMemoryCard.Box? = nil, actionTitle: String? = nil
        ) {
            self.tone = tone
            self.text = text
            self.box = box
            self.actionTitle = actionTitle
        }

        var symbol: String {
            switch tone {
            case .info: "info.circle"
            case .warning: "exclamationmark.triangle"
            case .error: "exclamationmark.octagon.fill"
            }
        }

        var token: ColorToken {
            switch tone {
            case .info: HaloTokens.Color.info
            case .warning: HaloTokens.Color.warning
            case .error: HaloTokens.Color.error
            }
        }
    }

    /// The one-line popover over the microphone (state 27).
    public struct MicPopover: Equatable, Sendable {
        public var text: String
        public var actionTitle: String

        public init(text: String, actionTitle: String) {
            self.text = text
            self.actionTitle = actionTitle
        }
    }

    /// The Look in chip: its label, its full form for VoiceOver and the tooltip, its symbol for the icon size class,
    /// and the checklist it opens (R2.6).
    public struct LookIn: Equatable {
        public var label: String
        public var fullLabel: String
        public var symbol: String
        public var narrowed: Bool
        public var menu: LookInMenuInput

        public init(label: String, fullLabel: String? = nil, symbol: String, narrowed: Bool, menu: LookInMenuInput) {
            self.label = label
            self.fullLabel = fullLabel ?? label
            self.symbol = symbol
            self.narrowed = narrowed
            self.menu = menu
        }
    }

    /// One row of the model menu (D9).
    public struct ModelItem: Equatable, Identifiable, Sendable {
        public var id: String
        public var title: String
        public var checked: Bool

        public init(id: String, title: String, checked: Bool) {
            self.id = id
            self.title = title
            self.checked = checked
        }
    }

    /// The model chip: "Qwen3.6 35B", the family alone under 560 ("Qwen3.6"), an icon under 440 (D11).
    public struct Model: Equatable, Sendable {
        public var label: String
        public var family: String
        public var spokenLabel: String
        public var tooltip: String
        public var items: [ModelItem]
        /// The menu's last row, "Get Model…", the only row when nothing is installed.
        public var getModelTitle: String

        public init(
            label: String, family: String, spokenLabel: String? = nil, tooltip: String, items: [ModelItem],
            getModelTitle: String = "Get Model…"
        ) {
            self.label = label
            self.family = family
            self.spokenLabel = spokenLabel ?? label
            self.tooltip = tooltip
            self.items = items
            self.getModelTitle = getModelTitle
        }
    }

    public struct Web: Equatable, Sendable {
        public struct Review: Equatable, Sendable {
            public let provider: String
            public let endpoint: URL
            public let query: String

            public init(provider: String, endpoint: URL, query: String) {
                self.provider = provider
                self.endpoint = endpoint
                self.query = query
            }
        }

        public let enabled: Bool
        public let expanded: Bool
        public let review: Review?
        public let canReview: Bool
        public let invalidQuery: Bool
        public let offline: Bool
        public let needsSetup: Bool

        public init(
            enabled: Bool, expanded: Bool, review: Review?, canReview: Bool, invalidQuery: Bool,
            offline: Bool = false, needsSetup: Bool = false
        ) {
            self.enabled = enabled
            self.expanded = expanded
            self.review = review
            self.canReview = canReview
            self.invalidQuery = invalidQuery
            self.offline = offline
            self.needsSetup = needsSetup
        }
    }

    public var host: Host
    public var placeholder: String
    /// Under 440 pt of composer width ("Ask anything", "Ask about 2 sources").
    public var shortPlaceholder: String
    public var notice: Notice?
    public var cards: [AskCardInput]
    public var lookIn: LookIn
    public var web: Web?
    public var model: Model
    public var sendSlot: SendSlot
    /// Send is enabled with text or a card; Stop is always enabled.
    public var canSend: Bool
    public var mic: Mic
    /// "Dictate (hold Fn)" in the window, "Hold Fn to dictate" in Quick Ask, with the owner's real key.
    public var micTooltip: String
    public var micPopover: MicPopover?
    public var isDropTarget: Bool
    /// "2 of 9 · this chat · Esc for draft" while walking history (R2.5).
    public var historyHint: String?
    public var historyHintTooltip: String?
    /// Quick Ask with no thread: Open in Halo sits in the row before the microphone (R2.1).
    public var showsOpenInHalo: Bool
    public var appearance: AskAppearance

    public init(
        host: Host = .main,
        placeholder: String,
        shortPlaceholder: String,
        notice: Notice? = nil,
        cards: [AskCardInput] = [],
        lookIn: LookIn,
        model: Model,
        sendSlot: SendSlot = .send,
        canSend: Bool = false,
        mic: Mic = .idle,
        micTooltip: String,
        micPopover: MicPopover? = nil,
        isDropTarget: Bool = false,
        historyHint: String? = nil,
        historyHintTooltip: String? = nil,
        showsOpenInHalo: Bool = false,
        appearance: AskAppearance = AskAppearance(),
        web: Web? = nil
    ) {
        self.host = host
        self.placeholder = placeholder
        self.shortPlaceholder = shortPlaceholder
        self.notice = notice
        self.cards = cards
        self.lookIn = lookIn
        self.web = web
        self.model = model
        self.sendSlot = sendSlot
        self.canSend = canSend
        self.mic = mic
        self.micTooltip = micTooltip
        self.micPopover = micPopover
        self.isDropTarget = isDropTarget
        self.historyHint = historyHint
        self.historyHintTooltip = historyHintTooltip
        self.showsOpenInHalo = showsOpenInHalo
        self.appearance = appearance
    }

    var maxLines: Int {
        Int(host == .main ? HaloTokens.Layout.composerMaxLines : HaloTokens.Layout.quickAskMaxLines)
    }

    var sendEnabled: Bool { sendSlot == .stop || canSend }

    var sendLabel: String {
        switch sendSlot {
        case .send: "Send"
        case .sendAsNewVersion: "Send as a new version"
        case .stop: "Stop reply"
        }
    }

    var sendTooltip: String {
        switch sendSlot {
        case .send: canSend ? "Send (Return)" : "Type a question to send."
        case .sendAsNewVersion: canSend ? "Send as a new version" : "Type a question to send."
        case .stop: "Stop (⌘.)"
        }
    }

    var isLive: Bool {
        if case .live = mic { return true }
        return false
    }
}

/// What the composer asks of its owner. Every closure runs on the main actor.
public struct AskComposerActions {
    /// Return: send, finish a dictation into the field, or queue while a reply writes (the owner decides).
    public var returnPressed: @MainActor () -> Void
    /// ⌘Return: send now (stops a running reply first).
    public var sendNow: @MainActor () -> Void
    public var send: @MainActor () -> Void
    public var stop: @MainActor () -> Void
    /// The Esc ladder (cancel dictation, cancel an edit, leave history, hide Quick Ask).
    public var escape: @MainActor () -> Void
    public var history: @MainActor (AskHistoryDirection) -> Bool
    public var longPaste: @MainActor (String) -> Void
    public var backspaceAtStart: @MainActor () -> Bool
    public var focusChanged: @MainActor (Bool) -> Void
    public var attach: @MainActor () -> Void
    /// Toggles a Look in row and returns the rows as they now read, so the open checklist updates in place.
    public var toggleLookIn: @MainActor (String) -> LookInMenuInput?
    public var chooseModel: @MainActor (String) -> Void
    public var getModel: @MainActor () -> Void
    public var mic: @MainActor () -> Void
    public var micPopoverAction: @MainActor () -> Void
    public var dismissMicPopover: @MainActor () -> Void
    public var noticeAction: @MainActor () -> Void
    public var tickNotice: @MainActor (Bool) -> Void
    public var openInHalo: @MainActor () -> Void
    public var dropTargeted: @MainActor (Bool) -> Void
    /// Files dropped on the composer; returns whether they were taken.
    public var dropFiles: @MainActor ([URL]) -> Bool
    public var card: AskCardActions
    public var toggleWebPanel: @MainActor () -> Void
    public var toggleWeb: @MainActor () -> Void
    public var reviewWeb: @MainActor () -> Void
    public var submitWeb: @MainActor () -> Void
    public var editWebQuery: @MainActor () -> Void
    public var closeWebPanel: @MainActor () -> Void

    @MainActor public init(
        returnPressed: @escaping @MainActor () -> Void = {},
        sendNow: @escaping @MainActor () -> Void = {},
        send: @escaping @MainActor () -> Void = {},
        stop: @escaping @MainActor () -> Void = {},
        escape: @escaping @MainActor () -> Void = {},
        history: @escaping @MainActor (AskHistoryDirection) -> Bool = { _ in false },
        longPaste: @escaping @MainActor (String) -> Void = { _ in },
        backspaceAtStart: @escaping @MainActor () -> Bool = { false },
        focusChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        attach: @escaping @MainActor () -> Void = {},
        toggleLookIn: @escaping @MainActor (String) -> LookInMenuInput? = { _ in nil },
        chooseModel: @escaping @MainActor (String) -> Void = { _ in },
        getModel: @escaping @MainActor () -> Void = {},
        mic: @escaping @MainActor () -> Void = {},
        micPopoverAction: @escaping @MainActor () -> Void = {},
        dismissMicPopover: @escaping @MainActor () -> Void = {},
        noticeAction: @escaping @MainActor () -> Void = {},
        tickNotice: @escaping @MainActor (Bool) -> Void = { _ in },
        openInHalo: @escaping @MainActor () -> Void = {},
        dropTargeted: @escaping @MainActor (Bool) -> Void = { _ in },
        dropFiles: @escaping @MainActor ([URL]) -> Bool = { _ in false },
        card: AskCardActions = AskCardActions(),
        toggleWebPanel: @escaping @MainActor () -> Void = {},
        toggleWeb: @escaping @MainActor () -> Void = {},
        reviewWeb: @escaping @MainActor () -> Void = {},
        submitWeb: @escaping @MainActor () -> Void = {},
        editWebQuery: @escaping @MainActor () -> Void = {},
        closeWebPanel: @escaping @MainActor () -> Void = {}
    ) {
        self.returnPressed = returnPressed
        self.sendNow = sendNow
        self.send = send
        self.stop = stop
        self.escape = escape
        self.history = history
        self.longPaste = longPaste
        self.backspaceAtStart = backspaceAtStart
        self.focusChanged = focusChanged
        self.attach = attach
        self.toggleLookIn = toggleLookIn
        self.chooseModel = chooseModel
        self.getModel = getModel
        self.mic = mic
        self.micPopoverAction = micPopoverAction
        self.dismissMicPopover = dismissMicPopover
        self.noticeAction = noticeAction
        self.tickNotice = tickNotice
        self.openInHalo = openInHalo
        self.dropTargeted = dropTargeted
        self.dropFiles = dropFiles
        self.card = card
        self.toggleWebPanel = toggleWebPanel
        self.toggleWeb = toggleWeb
        self.reviewWeb = reviewWeb
        self.submitWeb = submitWeb
        self.editWebQuery = editWebQuery
        self.closeWebPanel = closeWebPanel
    }
}

/// The composer's size classes by its own width (add-ask D11): the row never wraps; labels give way first.
public enum AskComposerSizeClass: Equatable, Sendable, Comparable {
    /// Under 440: Look in and the model become icon buttons; the placeholder takes its short form.
    case narrow
    /// Under 560: the model chip shows its family only.
    case compact
    case regular

    public init(composerWidth width: CGFloat) {
        if width < 440 {
            self = .narrow
        } else if width < 560 {
            self = .compact
        } else {
            self = .regular
        }
    }

    /// The history hint hides under 460 (R2.5).
    public static func showsHistoryHint(composerWidth width: CGFloat) -> Bool { width >= 460 }
}

/// The composer's fixed geometry (composer spec R2.9): one row of 32 pt controls at an 8 inset.
public enum AskComposerMetrics {
    public static let control: CGFloat = 32
    public static let inset: CGFloat = 8
    public static let fieldInset: CGFloat = 16
    public static let fieldToRow: CGFloat = 4
    public static let controlGap: CGFloat = 4
    public static let outlinedControlGap: CGFloat = 8
    public static let micToSend: CGFloat = 8
    public static let lookInMinWidth: CGFloat = 96
    /// The narrowest composer whose control row still fits.
    public static let minWidth: CGFloat = 320
    /// 16 + 20 + 4 + 32 + 8.
    public static let oneLineHeight: CGFloat =
        fieldInset + HaloTokens.Typography.readingHuman.lineHeight + fieldToRow + control + inset
}

/// The live hourglass capsule that replaces the microphone while dictating (composer spec 7, MARK PILLS).
public enum AskLiveCapsule {
    public static let glyph: CGFloat = 18
    public static let height: CGFloat = 32
    public static let timerGap: CGFloat = 8

    /// 48 × 32 while listening; 84 × 32 once the timer joins after 5 s.
    public static func size(withTimer: Bool) -> CGSize {
        CGSize(width: withTimer ? 84 : 48, height: height)
    }

    /// Padding around the mark alone: 15 across, 7 down.
    public static var markPadding: (horizontal: CGFloat, vertical: CGFloat) {
        let size = size(withTimer: false)
        return ((size.width - glyph) / 2, (size.height - glyph) / 2)
    }
}
