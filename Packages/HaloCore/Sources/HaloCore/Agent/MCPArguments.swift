import Foundation

/// The arguments of one call to a connected tool (add-agent-tools D11). What the card shows and what is sent come from
/// the same parsed object, so the owner approves exactly the bytes that leave the Mac.
public struct MCPArguments: Equatable, Sendable {
    /// The longest name of an argument.
    static let nameBytes = 128

    /// The JSON object Halo sends, written again from what it read.
    public let json: String
    /// Every top-level argument, sorted by name, as the card shows it.
    public let shown: [MCPSendCard.Argument]

    /// Checks that `text` is one JSON object, that the names the schema requires are there and that top-level types
    /// fit. The server checks the rest. The error is for the model and may hold its words, so it is never logged.
    public init(_ text: String, schema: String) throws(AgentCallError) {
        guard let object = Self.object(text), Self.depth(object) <= 64,
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { throw AgentCallError("the arguments are not a JSON object") }
        let schema = Self.object(schema) ?? [:]
        for case let name as String in schema["required"] as? [Any] ?? [] where object[name] == nil {
            throw AgentCallError("missing required argument \(name)")
        }
        let properties = schema["properties"] as? [String: Any] ?? [:]
        let allowsOthers = schema["properties"] == nil || schema["additionalProperties"] as? Bool != false
        for (name, value) in object.sorted(by: { $0.key < $1.key }) {
            // The model writes the names too, so text it read could travel in one.
            guard name.utf8.count <= Self.nameBytes else { throw AgentCallError("the name of an argument is too long") }
            guard allowsOthers || properties[name] != nil else { throw AgentCallError("unexpected argument \(name)") }
            let type = (properties[name] as? [String: Any])?["type"]
            let types = (type as? String).map { [$0] } ?? (type as? [Any])?.compactMap { $0 as? String } ?? []
            guard types.isEmpty || types.contains(where: { Self.fits(value, $0) }) else {
                throw AgentCallError("argument \(name) is not a valid \(types.joined(separator: " or "))")
            }
        }
        json = String(decoding: data, as: UTF8.self)
        shown = object.sorted { $0.key < $1.key }.map { name, value in
            let written =
                (value as? String)
                ?? (try? JSONSerialization.data(
                    withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])).map {
                    String(decoding: $0, as: UTF8.self)
                } ?? ""
            return MCPSendCard.Argument(name: name, value: written)
        }
    }

    private static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func fits(_ value: Any, _ type: String) -> Bool {
        let isBoolean = CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
        switch type {
        case "string": return value is String
        case "boolean": return isBoolean
        case "integer":
            return !isBoolean && (value as? NSNumber).map { $0.doubleValue.rounded() == $0.doubleValue } == true
        case "number": return !isBoolean && value is NSNumber
        case "array": return value is [Any]
        case "object": return value is [String: Any]
        case "null": return value is NSNull
        default: return true
        }
    }

    private static func depth(_ value: Any, level: Int = 1) -> Int {
        guard level <= 64 else { return level }
        let inner = (value as? [String: Any]).map { Array($0.values) } ?? value as? [Any] ?? []
        return inner.reduce(level) { max($0, depth($1, level: level + 1)) }
    }
}
