import Foundation

/// What the card under an answer says about one call to a connected tool (add-agent-tools D11, D14). It shows
/// everything that would leave the Mac before it goes, and the same afterwards for a call that ran without asking.
/// Pure: `AskSendCardView` in HaloUI draws it.
public struct MCPSendCard: Equatable, Identifiable, Sendable {
    public enum Action: String, Equatable, Sendable, CaseIterable {
        case allowInThisChat = "Allow in This Chat"
        case allowOnce = "Allow Once"
        case dontAllow = "Don’t Allow"
    }

    public enum State: Equatable, Sendable {
        /// Nothing has left the Mac. The reply waits.
        case waiting
        /// Allowed. The answer is not here yet.
        case running
        /// It was sent and the server answered.
        case sent
        /// It was sent and the server, or the tool, said that it failed.
        case refused
        /// The request left and no answer came, so Halo does not know whether it worked. It is never sent again.
        case unknown
        /// It never left: Offline, no connection, or a tool that changed.
        case failed
        /// Don’t Allow, Stop, or five minutes without an answer.
        case declined
    }

    /// The one line that names what crosses the edge of the Mac. A program may reach the internet itself, so its
    /// words are weaker on purpose.
    public static let leavesText = "This leaves your Mac."
    public static let programText = "This can leave your Mac."
    public static let unknownText = "Sent. Halo does not know whether it worked."
    /// Arguments longer than this are cut until Show All.
    public static let shownCharacters = 400

    /// The step's id.
    public let id: String
    /// The name the owner gave the server.
    public var server: String
    /// Its HTTPS address, or the program's path.
    public var address: String
    public var kind: MCPServerKind
    /// The tool's own name, as the server spells it.
    public var tool: String
    /// Every argument, as `MCPArguments` read them.
    public var arguments: [Argument]
    public var state: State
    public var buttons: [Action]
    /// Why it did not work, such as "Offline is on." Never the server's own words.
    public var problem: String?
    /// Parts of the result that were not text and were left out.
    public var leftOut: Int

    public struct Argument: Equatable, Sendable {
        public var name: String
        public var value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }

        public var isLong: Bool { value.count > MCPSendCard.shownCharacters }

        public func shown(all: Bool) -> String {
            Self.visible(all || !isLong ? value : String(value.prefix(MCPSendCard.shownCharacters)))
        }

        /// Text can hold characters that draw nothing or turn the line around, and a server still reads them. The
        /// owner must see what leaves, so each is written as its number. Joiners inside emoji and Persian stay.
        static func visible(_ text: String) -> String {
            var shown = ""
            for scalar in text.unicodeScalars {
                let kind = scalar.properties
                let isHidden =
                    kind.isDefaultIgnorableCodePoint || kind.generalCategory == .control
                    || kind.generalCategory == .format || kind.generalCategory == .privateUse
                if isHidden, !["\n", "\t", "\u{200C}", "\u{200D}", "\u{FE0F}"].contains(scalar) {
                    shown += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
                } else {
                    shown.unicodeScalars.append(scalar)
                }
            }
            return shown
        }
    }

    public init(
        id: String, server: String, address: String, kind: MCPServerKind = .http, tool: String,
        arguments: [Argument], state: State, buttons: [Action] = [], problem: String? = nil, leftOut: Int = 0
    ) {
        self.id = id
        self.server = server
        self.address = address
        self.kind = kind
        self.tool = tool
        self.arguments = arguments
        self.state = state
        self.buttons = buttons
        self.problem = problem
        self.leftOut = leftOut
    }

    /// "Linear wants to run create_issue." before it goes, and what happened after.
    public var sentence: String {
        switch state {
        case .waiting: "\(server) wants to run \(tool)."
        case .running: "\(server) is running \(tool)."
        case .sent: "\(server) ran \(tool)."
        case .refused, .unknown: "\(server) was asked to run \(tool)."
        case .failed, .declined: "\(server) did not run \(tool)."
        }
    }

    public var leaves: String { kind == .program ? Self.programText : Self.leavesText }

    /// The line under the sentence. A waiting card says nothing more: its buttons say it.
    public var status: String? {
        switch state {
        case .waiting, .running, .sent: nil
        case .refused: "Sent. The server answered with an error."
        case .unknown: Self.unknownText
        case .failed: "Nothing was sent."
        case .declined: "Not sent."
        }
    }

    /// Whether the owner has yet to answer. The reply does not wait for anything else.
    public var isWaiting: Bool { state == .waiting }

    /// What VoiceOver reads for the card as one group; its buttons follow. A waiting card says so once.
    public var accessibilityLabel: String {
        var spoken = [sentence, leaves]
        if isWaiting { spoken.append("Waiting for you") }
        if let status { spoken.append(status) }
        if let problem { spoken.append(problem) }
        return spoken.joined(separator: " ")
    }
}
