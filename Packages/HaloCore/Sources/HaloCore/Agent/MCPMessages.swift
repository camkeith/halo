import Foundation

/// The wire of Halo's own MCP client (add-agent-tools D12). Halo speaks five methods over one request and one answer,
/// so the whole protocol is these types plus `MCPConnection`. Pure: it opens no connection and reads no setting.
public enum MCPProtocol {
    /// The version Halo offers in `initialize`.
    public static let preferred = "2025-11-25"
    /// The versions Halo accepts back from an HTTPS server.
    public static let accepted = [preferred, "2025-06-18", "2025-03-26"]
    /// A program may answer with the first version too.
    public static let programAccepted = accepted + ["2024-11-05"]

    /// One answer, so a server cannot fill memory.
    public static let answerBytes = 1_024 * 1_024
    /// A whole tool list, over all its pages.
    public static let toolListBytes = 2 * 1_024 * 1_024
    public static let tools = 250
    /// One call, from the request to its answer.
    public static let callSeconds = 60.0
    /// Connecting, which for a program includes its first start.
    public static let startSeconds = 120.0

    public static let clientName = "Halo"

    public enum Method: String, Sendable {
        case initialize
        case initialized = "notifications/initialized"
        case toolsList = "tools/list"
        case toolsCall = "tools/call"
        case cancelled = "notifications/cancelled"
    }
}

/// What went wrong with a server. Its associated text is the server's own and never reaches a log line.
public enum MCPFailure: Error, Equatable, Sendable {
    /// The handshake came back with a version Halo does not read.
    case unknownVersion
    /// The session id the server gave is gone, so Halo must connect again.
    case sessionExpired
    /// 401, with the `WWW-Authenticate` value when the server sent one.
    case needsSignIn(challenge: String?)
    case rejected(status: Int)
    /// A redirect, so no token is sent on to another host.
    case redirected
    case tooLarge
    case malformed
    case timedOut
    case cancelled
    /// The server answered the request with a JSON-RPC error.
    case server(code: Int, message: String)
    /// A program that did not start.
    case notStarted
    /// Halo never reached the server, so nothing left the Mac.
    case notReached
    /// Offline was on before the request left.
    case offline
    /// The connection ended after the request left and before its answer.
    case dropped

    /// Any error of a transport as one of these. An unknown one counts as a dropped connection, because the request
    /// may have left.
    public init(_ error: any Error) {
        self = (error as? MCPFailure) ?? (error is CancellationError ? .cancelled : .dropped)
    }

    /// The one code that a log line may carry. It names no server, tool, address or text.
    public var code: String {
        switch self {
        case .unknownVersion: "version"
        case .sessionExpired: "session"
        case .needsSignIn: "signIn"
        case .rejected: "status"
        case .redirected: "redirect"
        case .tooLarge: "tooLarge"
        case .malformed: "malformed"
        case .timedOut: "timedOut"
        case .cancelled: "cancelled"
        case .server: "server"
        case .notStarted: "notStarted"
        case .notReached: "notReached"
        case .offline: "offline"
        case .dropped: "dropped"
        }
    }

    /// One sentence for Settings and the card. It never repeats the server's own words.
    public var sentence: String {
        switch self {
        case .unknownVersion: "This server needs a newer version of Halo."
        case .sessionExpired: "The server ended the connection. Try again."
        case .needsSignIn: "This server did not accept the token."
        case .rejected(let status): "The server refused the request (\(status))."
        case .redirected: "The server points to another address. Halo did not follow it."
        case .tooLarge: "The server sent more than Halo reads."
        case .malformed: "Halo could not read the server’s answer."
        case .timedOut: "The server took too long."
        case .cancelled: "Stopped."
        case .server: "The server answered with an error."
        case .notStarted: "The program did not start."
        case .notReached: "Halo could not reach the server."
        case .offline: "Off while Offline is on."
        case .dropped: "The connection ended before the answer."
        }
    }

    /// How far the arguments of a call came when the call itself, and not the handshake before it, ended like this.
    /// Whatever is not certain counts as unknown (D11).
    public var reach: MCPCallError.Reach {
        switch self {
        case .notReached, .offline, .notStarted: .notSent
        case .needsSignIn, .sessionExpired, .redirected, .server: .answered
        // A 4xx refuses the request. After a 5xx the tool may have run.
        case .rejected(let status): (400..<500).contains(status) ? .answered : .unknown
        case .unknownVersion, .tooLarge, .malformed, .timedOut, .cancelled, .dropped: .unknown
        }
    }
}

/// A call that gave no result, and whether its arguments left the Mac.
public struct MCPCallError: Error, Equatable, Sendable {
    public enum Reach: Equatable, Sendable {
        case notSent
        /// It was sent and the server said no.
        case answered
        /// It was sent, or may have been, and Halo does not know whether it worked.
        case unknown
    }

    public var failure: MCPFailure
    public var reach: Reach

    public init(_ failure: MCPFailure, reach: Reach) {
        self.failure = failure
        self.reach = reach
    }
}

/// One message Halo sends. `id` is nil for a notification, which has no answer.
public struct MCPOutgoing: Equatable, Sendable {
    public var method: MCPProtocol.Method
    public var id: Int?
    /// The JSON text of `params`, already built. Nil leaves the member out.
    public var parameters: String?

    public init(method: MCPProtocol.Method, id: Int? = nil, parameters: String? = nil) {
        self.method = method
        self.id = id
        self.parameters = parameters
    }

    /// The request body. Halo writes the JSON itself, so the member order is fixed and no encoder setting can change
    /// it.
    public var body: Data {
        var text = #"{"jsonrpc":"2.0""#
        if let id { text += #","id":\#(id)"# }
        text += #","method":"\#(method.rawValue)""#
        if let parameters { text += #","params":\#(parameters)"# }
        return Data((text + "}").utf8)
    }

    public static func initialize() -> MCPOutgoing {
        MCPOutgoing(
            method: .initialize, id: 1,
            parameters: #"{"protocolVersion":"\#(MCPProtocol.preferred)","capabilities":{},"#
                + #""clientInfo":{"name":"\#(MCPProtocol.clientName)","version":"1"}}"#)
    }

    public static func initialized() -> MCPOutgoing { MCPOutgoing(method: .initialized) }

    public static func toolsList(id: Int, cursor: String?) -> MCPOutgoing {
        MCPOutgoing(
            method: .toolsList, id: id,
            parameters: cursor.map { #"{"cursor":\#(MCPJSON.text($0))}"# } ?? "{}")
    }

    /// `arguments` is `MCPArguments.json`, one JSON object.
    public static func toolsCall(id: Int, name: String, arguments: String) -> MCPOutgoing {
        MCPOutgoing(
            method: .toolsCall, id: id,
            parameters: #"{"name":\#(MCPJSON.text(name)),"arguments":\#(arguments)}"#)
    }

    public static func cancelled(id: Int) -> MCPOutgoing {
        MCPOutgoing(method: .cancelled, parameters: #"{"requestId":\#(id)}"#)
    }
}

/// JSON text that Halo writes by hand, so that no encoder setting can reorder or escape it differently.
public enum MCPJSON {
    /// One JSON string, with the escapes the standard requires.
    public static func text(_ value: String) -> String {
        var out = "\""
        for character in value.unicodeScalars {
            switch character {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if character.value < 0x20 || character.value == 0x7F {
                    out += String(format: "\\u%04x", character.value)
                } else {
                    out.unicodeScalars.append(character)
                }
            }
        }
        return out + "\""
    }
}

/// One JSON-RPC message that came back. A server may send its own requests; Halo answers a `ping`, refuses every other
/// one with "method not found", and never acts on them.
public enum MCPIncoming: Equatable, Sendable {
    /// An answer to one of Halo's requests.
    case result(id: Int, json: String)
    case failure(id: Int, code: Int, message: String)
    /// A request from the server. `id` is its JSON text, because a server may number its requests with strings.
    case request(id: String, method: String)
    /// A notification from the server, which Halo drops.
    case notification(method: String)

    /// Reads what one body or one line holds: a message, or a batch of them, which version 2025-03-26 still allows.
    public static func read(_ data: Data) throws(MCPFailure) -> [MCPIncoming] {
        guard let any = try? JSONSerialization.jsonObject(with: data) else { throw .malformed }
        guard let batch = any as? [Any] else { return [try message(any)] }
        guard !batch.isEmpty else { throw .malformed }
        var messages: [MCPIncoming] = []
        for item in batch { messages.append(try message(item)) }
        return messages
    }

    private static func message(_ any: Any) throws(MCPFailure) -> MCPIncoming {
        guard let object = any as? [String: Any], object["jsonrpc"] as? String == "2.0" else { throw .malformed }
        if let method = object["method"] as? String {
            if let id = object["id"] as? String { return .request(id: MCPJSON.text(id), method: method) }
            if let id = object["id"] as? Int { return .request(id: String(id), method: method) }
            return .notification(method: method)
        }
        guard let id = object["id"] as? Int else { throw .malformed }
        if let error = object["error"] as? [String: Any] {
            return .failure(id: id, code: error["code"] as? Int ?? 0, message: error["message"] as? String ?? "")
        }
        // Every result of the protocol is an object. JSONSerialization ends the app when it is asked to write a bare
        // string or number, so nothing else may pass.
        guard let result = object["result"] as? [String: Any],
            let json = try? JSONSerialization.data(withJSONObject: result)
        else { throw .malformed }
        return .result(id: id, json: String(decoding: json, as: UTF8.self))
    }

    /// What Halo sends back to a request from the server.
    public static func answer(id: String, method: String) -> Data {
        method == "ping"
            ? Data(#"{"jsonrpc":"2.0","id":\#(id),"result":{}}"#.utf8)
            : Data(#"{"jsonrpc":"2.0","id":\#(id),"error":{"code":-32601,"message":"method not found"}}"#.utf8)
    }
}

/// An event stream answer, read as it arrives. Only the `data` of each event is kept, as the HTTP part of the MCP
/// specification says, and the whole stream is bounded. It works on bytes: a Swift `Character` joins a carriage
/// return and a line feed into one, so a line scan over characters would miss every CRLF a server sends. Each byte is
/// looked at once, so a stream of a million empty lines costs no more than one long line.
public struct MCPEventStream: Sendable {
    private var line: [UInt8] = []
    private var event: [UInt8] = []
    private var afterReturn = false
    private var seen = 0
    private let limit: Int

    public init(limit: Int = MCPProtocol.answerBytes) {
        self.limit = limit
    }

    /// The finished `data` payloads in `bytes`, in order.
    public mutating func read(_ bytes: Data) throws(MCPFailure) -> [Data] {
        seen += bytes.count
        guard seen <= limit else { throw .tooLarge }
        var payloads: [Data] = []
        for byte in bytes {
            let isSecondHalf = afterReturn && byte == UInt8(ascii: "\n")
            afterReturn = byte == UInt8(ascii: "\r")
            if isSecondHalf { continue }
            guard afterReturn || byte == UInt8(ascii: "\n") else {
                line.append(byte)
                continue
            }
            if line.isEmpty {
                if let payload = takeEvent() { payloads.append(payload) }
            } else {
                endLine()
            }
        }
        return payloads
    }

    /// The last event, when the stream ended without a blank line after it.
    public mutating func finish() -> Data? {
        if !line.isEmpty { endLine() }
        return takeEvent()
    }

    private mutating func takeEvent() -> Data? {
        defer { event = [] }
        return event.isEmpty ? nil : Data(event)
    }

    /// Adds the value of a `data` line to the event. A comment starts with a colon, so its field is empty.
    private mutating func endLine() {
        defer { line = [] }
        let field = line.prefix { $0 != UInt8(ascii: ":") }
        guard field.elementsEqual("data".utf8) else { return }
        var value = line.dropFirst(field.count + 1)
        if value.first == UInt8(ascii: " ") { value = value.dropFirst() }
        if !event.isEmpty { event.append(UInt8(ascii: "\n")) }
        event += value
    }
}
