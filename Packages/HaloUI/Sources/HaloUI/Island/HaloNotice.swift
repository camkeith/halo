import Foundation

/// One of Halo's own notices (improve-notch-island D16, report 17 §5.1). Both renderers, the notch and the
/// floating bar's card, draw the same value with the same words; `NoticeCatalog` builds every one and
/// `NoticeQueue` orders them. A notice never carries transcript text, a file path or clipboard contents.
public struct HaloNotice: Sendable, Equatable {
    /// The catalog row (report 17 §5.2 plus D16's additions).
    public enum Row: String, Sendable, CaseIterable {
        case b1, b2, b4, b5
        case d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, d11, d12, d13, pasteboardRejected, quitting, c1, t1
        case h1, h2, h3, h4, h5, l1, m3, m4, m5
        case m2, m6, c2, personal, operationResult
    }

    /// P0: the key just pressed cannot work. P1: what happened to the dictation that just ended. P2: Halo needs
    /// something. P3: background information.
    public enum Tier: Int, Sendable, Comparable, CaseIterable {
        case p0, p1, p2, p3

        public static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Role: Sendable, Equatable, CaseIterable {
        case info, warning, error

        /// The filled badge on the ink-3 mark, drawn inside a 1.5 pt island-hull knockout ring.
        public var badgeSymbol: String {
            switch self {
            case .info: "info.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.octagon.fill"
            }
        }
    }

    /// The one compact reading in the right wing.
    public enum Trailing: Sendable, Equatable {
        case symbol(String)
        /// A short figure, such as a download percentage.
        case figure(String)
    }

    public struct Action: Sendable, Equatable {
        /// What the App does when the action is chosen.
        public enum Effect: Sendable, Equatable {
            /// Privacy & Security at the pane for the running regime.
            case openPrivacy
            /// Ask macOS for the microphone, where it never asked.
            case allowMicrophone
            case openModels
            /// The microphone menu.
            case chooseMicrophone
            case restartSpeech
            /// Paste the last dictation into the frontmost app.
            case pasteLast
            /// The last dictation, pushed in Dictations.
            case openLastDictation
            /// The Dictations section.
            case openDictations
            /// Today's note in the main window (add-notes-editor D17).
            case openToday
            /// The recovered dictations in Dictations.
            case openRecovered
            /// The history retry pass, in place, without activating Halo.
            case retryTranscription
            case showHalo
            case quitAndReopen
            /// Download the model again (Try again, Download again).
            case downloadModel
            case personal
            /// A feature's own action (Ask, meetings), held by `NoticeCenter` beside the queue's token.
            case feature
        }

        public enum Activation: Sendable, Equatable {
            case none, halo, systemSettings
        }

        public var symbol: String
        /// The full help tag and VoiceOver label.
        public var verb: String
        var shortVerb: String?
        public var caption: String { shortVerb ?? verb }
        public var effect: Effect
        public var activates: Activation

        public init(symbol: String, verb: String, effect: Effect, activates: Activation) {
            self.symbol = symbol
            self.verb = verb
            self.effect = effect
            self.activates = activates
        }
    }

    /// Where the notice stays after it closes.
    public enum Home: Sendable, Equatable {
        /// The status item's notice line, kept 120 s.
        case menuLine
        /// Halo Needs Attention.
        case attention
        case dictations
        /// Settings › Models.
        case models
        case diagnostics
        case statusMenu
        case none
    }

    public struct Announcement: Sendable, Equatable {
        public enum Priority: Sendable, Equatable {
            case high, medium
        }

        public var text: String
        public var priority: Priority

        public init(text: String, priority: Priority) {
            self.text = text
            self.priority = priority
        }
    }

    public var row: Row
    /// Coalescing identity: within a key the newest notice replaces the old one in place.
    public var key: String
    public var tier: Tier
    public var role: Role
    public var trailing: Trailing?
    /// One line, SF 13 Medium.
    public var title: String
    /// One line, SF 12.
    public var detail: String?
    var fullTitle: String?
    var fullDetail: String?
    public var accessibilityTitle: String { fullTitle ?? title }
    public var accessibilityDetail: String? { fullDetail ?? detail }
    public var action: Action?
    /// The source of an outcome action, attached by the app when the dictation settles.
    public var sourceSessionID: UUID?
    /// An opaque reference to private copy and its action while a personal toast is live.
    public var personalID: UUID?
    /// An opaque reference to a feature toast's actions while it is live (`NoticeCatalog.feature`).
    public var featureID: UUID?
    /// Assigned by the app for a particular model failure, even when later failures display identical copy.
    public var modelFailureID: UUID?
    /// True only for a blocker emitted directly in response to the dictation hotkey.
    var fromHotkey = false
    /// Seconds at the Standard setting of "Keep notices on screen".
    public var life: TimeInterval
    public var home: Home
    public var announce: Announcement

    public init(
        row: Row, key: String, tier: Tier, role: Role, trailing: Trailing?, title: String, detail: String?,
        action: Action?, life: TimeInterval, home: Home, announce: Announcement
    ) {
        self.row = row
        self.key = key
        self.tier = tier
        self.role = role
        self.trailing = trailing
        self.title = title
        self.detail = detail
        self.action = action
        self.life = life
        self.home = home
        self.announce = announce
    }

    /// C2 confirms the user's own chord and stays compact (D16).
    public var neverExpands: Bool { row == .c2 }
}
