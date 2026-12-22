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
    /// What VoiceOver hears once when a card begins to wait.
    public static let waitingForYou = "Waiting for you"
    public static let unknownText = "Sent. Halo does not know whether it worked."
    /// Arguments longer than this are cut until Show All. In Unicode scalars, like every length here.
    public static let shownCharacters = 400
    static let nameCharacters = 128
    /// The line on a card that asks because of the call before it.
    public static let earlierUnknown = "An earlier call may have worked."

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

        /// Counted in scalars: one character can hold thousands of marks, and it would look short.
        public var isLong: Bool { value.unicodeScalars.count > MCPSendCard.shownCharacters }
        /// How much Show All adds.
        public var hiddenCharacters: Int { max(0, value.unicodeScalars.count - MCPSendCard.shownCharacters) }

        public func shown(all: Bool) -> String {
            MCPSendCard.visible(value, atMost: all ? nil : MCPSendCard.shownCharacters)
        }

        public var shownName: String { MCPSendCard.visible(name, atMost: MCPSendCard.nameCharacters) }
    }

    /// `text` for the owner's eyes, and never for the server. Text can hold characters that draw nothing or turn the
    /// line around, and whoever gets it still reads them, so each is written as its number. A joiner or a selector
    /// stays only where it does its job: one between two emoji, or one between two letters of a script that uses it.
    public static func visible(_ text: String, atMost limit: Int? = nil) -> String {
        let scalars = Array(text.unicodeScalars)
        var shown = ""
        for (index, scalar) in scalars.prefix(limit ?? scalars.count).enumerated() {
            let kind = scalar.properties
            let isHidden =
                kind.isDefaultIgnorableCodePoint || kind.generalCategory == .control || kind.generalCategory == .format
                || kind.generalCategory == .privateUse || kind.generalCategory == .unassigned
            if isHidden, scalar != "\n", scalar != "\t", !works(at: index, in: scalars) {
                shown += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else {
                shown.unicodeScalars.append(scalar)
            }
        }
        return shown
    }

    /// Whether the joiner or selector at `index` changes how its neighbors are drawn.
    private static func works(at index: Int, in scalars: [Unicode.Scalar]) -> Bool {
        guard index > 0 else { return false }
        let before = scalars[index - 1]
        let after = index + 1 < scalars.count ? scalars[index + 1] : nil
        switch scalars[index] {
        case "\u{FE0F}":
            // Digits, # and * are emoji only as a keycap.
            return before.properties.isEmoji && (!before.isASCII || after == "\u{20E3}")
        case "\u{200D}":
            // The emoji before it may have its selector or its skin tone.
            let base = before == "\u{FE0F}" && index > 1 ? scalars[index - 2] : before
            if isPicture(base), let after, isPicture(after) { return true }
            return joinsLetters(before, after)
        case "\u{200C}": return joinsLetters(before, after)
        default: return false
        }
    }

    private static func isPicture(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isEmoji && !scalar.isASCII }

    /// Persian, Urdu and the scripts of India write words with a joiner or a non-joiner inside.
    private static func joinsLetters(_ before: Unicode.Scalar, _ after: Unicode.Scalar?) -> Bool {
        guard let after else { return false }
        let scripts: [ClosedRange<UInt32>] = [0x0600...0x08FF, 0x0900...0x0DFF]
        return scripts.contains { script in
            [before, after].allSatisfy { script.contains($0.value) && ($0.properties.isAlphabetic || isMark($0)) }
        }
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        [.nonspacingMark, .spacingMark].contains(scalar.properties.generalCategory)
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
        let server = Self.visible(server, atMost: Self.nameCharacters)
        let tool = Self.visible(tool, atMost: Self.nameCharacters)
        return switch state {
        case .waiting: "\(server) wants to run \(tool)."
        case .running: "\(server) is running \(tool)."
        case .sent: "\(server) ran \(tool)."
        case .refused, .unknown: "\(server) was asked to run \(tool)."
        case .failed, .declined: "\(server) did not run \(tool)."
        }
    }

    public var shownAddress: String { Self.visible(address) }

    /// Nil when nothing left: the card must not say both.
    public var leaves: String? {
        switch state {
        case .failed, .declined: nil
        case .waiting, .running, .sent, .refused, .unknown: kind == .program ? Self.programText : Self.leavesText
        }
    }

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
        var spoken = [sentence] + [leaves].compactMap { $0 }
        if isWaiting { spoken.append(Self.waitingForYou) }
        if let status { spoken.append(status) }
        if let problem { spoken.append(problem) }
        return spoken.joined(separator: " ")
    }
}
