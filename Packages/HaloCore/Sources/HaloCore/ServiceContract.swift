import Foundation

/// The embedded XPC services (design.md D5).
public enum ServiceKind: String, Codable, Sendable, CaseIterable {
    case speech, llm

    /// The service's bundle identifier, derived from the app's so it is never hard-coded.
    public func serviceName(forMainBundleIdentifier mainBundleIdentifier: String) -> String {
        "\(mainBundleIdentifier).\(rawValue)"
    }
}

/// A service's answer to a ping; crosses XPC as JSON-encoded `Data`.
public struct PingReply: Codable, Sendable, Equatable {
    public var kind: ServiceKind
    public var version: String
    public var build: String
    public var processID: Int32

    public init(kind: ServiceKind, version: String, build: String, processID: Int32) {
        self.kind = kind
        self.version = version
        self.build = build
        self.processID = processID
    }

    public func jsonData() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public init(jsonData: Data) throws {
        self = try JSONDecoder().decode(PingReply.self, from: jsonData)
    }
}

/// The one protocol both services export.
@objc(HaloServiceXPC) public protocol HaloServiceXPC {
    func ping(withReply reply: @escaping @Sendable (Data) -> Void)
}

/// Failures a service call can report; strings keep it `Sendable`.
public enum ServiceClientError: Error, Sendable, Equatable {
    case connectionFailed(description: String)
    case badReply(description: String)
}
