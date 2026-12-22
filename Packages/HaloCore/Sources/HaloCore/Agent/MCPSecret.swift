import Foundation

/// What Halo keeps in the login keychain for one connected server, one item per server (add-agent-tools D12, D13). It is
/// never in the database, in a log line or in an error.
public enum MCPSecret: Codable, Equatable, Sendable {
    /// A personal token the owner pasted.
    case token(String)
    /// A sign-in with the browser.
    case session(Session)
    /// The environment variables of a program. All of them are here, not only those marked as secret.
    case variables([Variable])

    public struct Session: Codable, Equatable, Sendable {
        public var tokens: MCPSignInFlow.Tokens
        public var client: MCPSignInFlow.Client
        /// Where the sign-in took place. A refresh goes only there, whatever the server says later.
        public var tokenEndpoint: String
        public var resource: String

        public init(
            tokens: MCPSignInFlow.Tokens, client: MCPSignInFlow.Client, tokenEndpoint: String, resource: String
        ) {
            self.tokens = tokens
            self.client = client
            self.tokenEndpoint = tokenEndpoint
            self.resource = resource
        }
    }

    public struct Variable: Codable, Equatable, Sendable {
        public var name: String
        public var value: String
        /// Settings shows dots instead of the value.
        public var isSecret: Bool

        public init(name: String, value: String, isSecret: Bool) {
            self.name = name
            self.value = value
            self.isSecret = isSecret
        }
    }

    /// Whether `token` can be a header value: visible ASCII, as the Exa key.
    public static func isUsableToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.allSatisfy { (33...126).contains($0) }
    }
}
