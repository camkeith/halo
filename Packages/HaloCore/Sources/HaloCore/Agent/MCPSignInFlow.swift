import CryptoKit
import Foundation

/// Sign in with the browser, as the MCP authorization part describes (add-agent-tools D12, slice 6). Pure: it opens
/// no browser, listens on no port and stores no token. `App/MCP/MCPSignIn.swift` does those three things with this.
public enum MCPSignInFlow {
    /// The local address the answer comes back to. One request, then the listener closes.
    public static let callbackPath = "/callback"
    /// How long the owner has to finish in the browser.
    public static let waitSeconds = 5.0 * 60

    public enum Refusal: Error, Equatable, Sendable {
        /// The metadata speaks for another server, so no token is asked for.
        case foreignOrigin
        /// A callback with a state value Halo did not send, or one it already used.
        case unknownState
        /// The server sent back an OAuth error.
        case refused(String)
        case malformed
        /// The server registers no clients by itself, so the owner has to enter an id.
        case needsClientID
        /// The owner did not finish in the browser within `waitSeconds`.
        case timedOut
        case cancelled

        public var code: String {
            switch self {
            case .foreignOrigin: "origin"
            case .unknownState: "state"
            case .refused: "refused"
            case .malformed: "malformed"
            case .needsClientID: "client"
            case .timedOut: "timedOut"
            case .cancelled: "cancelled"
            }
        }

        /// One sentence for Settings. It never repeats the server's own words.
        public var sentence: String {
            switch self {
            case .foreignOrigin: "The sign-in information names another server, so Halo stopped."
            case .unknownState: "The browser came back with an answer Halo did not ask for."
            case .refused: "The server refused the sign-in."
            case .malformed: "Halo could not read the server’s sign-in information."
            case .needsClientID: "This server needs a client ID. Enter one, or use a personal token."
            case .timedOut: "The sign-in took longer than five minutes. Try again."
            case .cancelled: "Stopped."
            }
        }
    }

    // MARK: PKCE

    /// One sign-in attempt: its verifier and the one-time state. Each attempt makes a new pair.
    public struct Attempt: Equatable, Sendable {
        public var verifier: String
        public var state: String
        public var redirect: String

        public init(verifier: String, state: String, redirect: String) {
            self.verifier = verifier
            self.state = state
            self.redirect = redirect
        }

        public var challenge: String { MCPSignInFlow.challenge(for: verifier) }
    }

    /// A fresh attempt for a listener on `port`.
    public static func attempt(port: Int, random: () -> Data = { randomBytes(32) }) -> Attempt {
        Attempt(
            verifier: base64URL(random()), state: base64URL(random()),
            redirect: "http://127.0.0.1:\(port)\(callbackPath)")
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func randomBytes(_ count: Int) -> Data {
        // The system generator is the cryptographic one on macOS.
        Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    // MARK: Metadata

    /// What a 401 says about signing in: where the resource metadata is, and the scopes this server asks for.
    public struct Challenge: Equatable, Sendable {
        public var metadata: String?
        public var scope: String?

        public init(_ header: String?) {
            metadata = Self.value("resource_metadata", in: header ?? "")
            scope = Self.value("scope", in: header ?? "")
        }

        /// The value of one parameter, quoted or not.
        private static func value(_ name: String, in header: String) -> String? {
            let pattern = #"(?:^|[\s,])\#(name)\s*=\s*(?:"([^"]*)"|([^\s",]+))"#
            guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                let match = expression.firstMatch(in: header, range: NSRange(header.startIndex..., in: header))
            else { return nil }
            let value = [1, 2].compactMap { Range(match.range(at: $0), in: header) }.first.map { String(header[$0]) }
            return value?.isEmpty == true ? nil : value
        }
    }

    /// Where the resource metadata may be, in the order the specification gives. An address in the challenge counts
    /// only on the server's own origin, and then it is the only one.
    public static func resourceMetadataAddresses(
        server address: String, challenge: Challenge
    ) throws(Refusal) -> [String] {
        if let metadata = challenge.metadata {
            guard MCPAddress.sameOrigin(metadata, address) else { throw .foreignOrigin }
            return [metadata]
        }
        guard let origin = MCPAddress.origin(address) else { throw .malformed }
        let wellKnown = origin + "/.well-known/oauth-protected-resource"
        let path = path(of: address)
        return path.isEmpty ? [wellKnown] : [wellKnown + path, wellKnown]
    }

    /// Where an authorization server keeps its metadata, in the order the specification gives.
    public static func serverMetadataAddresses(issuer: String) throws(Refusal) -> [String] {
        guard let origin = MCPAddress.origin(issuer) else { throw .malformed }
        let path = path(of: issuer)
        let inserted = ["oauth-authorization-server", "openid-configuration"].map {
            "\(origin)/.well-known/\($0)\(path)"
        }
        return path.isEmpty ? inserted : inserted + ["\(origin)\(path)/.well-known/openid-configuration"]
    }

    private static func path(of address: String) -> String {
        var path = URLComponents(string: address)?.percentEncodedPath ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// What the MCP server says about itself.
    public struct Resource: Equatable, Sendable {
        /// Its own identifier, which goes into every request for a token, so a token for another server is no use.
        public var identifier: String
        public var issuer: String
        public var scopes: [String]

        public init(identifier: String, issuer: String, scopes: [String] = []) {
            self.identifier = identifier
            self.issuer = issuer
            self.scopes = scopes
        }

        /// A server without resource metadata, as version 2025-03-26 had them: it signs people in itself.
        public init?(withoutMetadata address: String) {
            guard let origin = MCPAddress.origin(address) else { return nil }
            self.init(identifier: address, issuer: origin)
        }
    }

    /// Reads the resource metadata. The resource it names must be the server Halo is talking to.
    public static func resource(metadata json: String, server address: String) throws(Refusal) -> Resource {
        guard let object = object(json), let identifier = object["resource"] as? String,
            let issuer = (object["authorization_servers"] as? [Any])?.first as? String, MCPAddress.valid(issuer) != nil
        else { throw .malformed }
        guard MCPAddress.sameOrigin(identifier, address) else { throw .foreignOrigin }
        return Resource(
            identifier: identifier, issuer: issuer, scopes: strings(object["scopes_supported"]))
    }

    /// Where the owner signs in and where the code is exchanged.
    public struct Endpoints: Equatable, Sendable {
        public var authorization: String
        public var token: String
        /// Dynamic client registration, when the server offers it. Nil means the owner enters a client id.
        public var registration: String?
        /// Whether a client without a secret may ask for a token. Halo asks for no secret then.
        public var acceptsPublicClients: Bool

        public init(
            authorization: String, token: String, registration: String? = nil, acceptsPublicClients: Bool = true
        ) {
            self.authorization = authorization
            self.token = token
            self.registration = registration
            self.acceptsPublicClients = acceptsPublicClients
        }
    }

    /// Reads the authorization server's metadata. Its `issuer` must be the server it was asked of. The endpoints may be
    /// on other hosts of the issuer's choice, as at Vercel and Figma, but only over HTTPS. A server that does not
    /// list S256 has no PKCE, and the specification says to stop there.
    public static func endpoints(metadata json: String, issuer: String) throws(Refusal) -> Endpoints {
        guard let object = object(json) else { throw .malformed }
        guard let stated = object["issuer"] as? String, MCPAddress.sameOrigin(stated, issuer) else {
            throw .foreignOrigin
        }
        guard let authorization = object["authorization_endpoint"] as? String,
            let token = object["token_endpoint"] as? String
        else { throw .malformed }
        let registration = object["registration_endpoint"] as? String
        guard [authorization, token, registration].allSatisfy({ $0.map { MCPAddress.valid($0) != nil } ?? true }),
            strings(object["code_challenge_methods_supported"]).contains("S256")
        else { throw .malformed }
        let methods = strings(object["token_endpoint_auth_methods_supported"])
        return Endpoints(
            authorization: authorization, token: token, registration: registration,
            acceptsPublicClients: methods.isEmpty || methods.contains("none"))
    }

    private static func strings(_ value: Any?) -> [String] { (value as? [Any])?.compactMap { $0 as? String } ?? [] }

    // MARK: The browser

    /// The address the browser opens. The owner sees its host before anything opens. The scopes are those of the
    /// challenge, else those of the resource, else none, as the specification orders them.
    public static func authorizationURL(
        _ endpoints: Endpoints, attempt: Attempt, client: Client, resource: Resource, challenge: Challenge
    ) -> URL? {
        guard var parts = URLComponents(string: endpoints.authorization) else { return nil }
        var items = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: client.id),
            URLQueryItem(name: "redirect_uri", value: attempt.redirect),
            URLQueryItem(name: "code_challenge", value: attempt.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: attempt.state),
            URLQueryItem(name: "resource", value: resource.identifier),
        ]
        let scope = challenge.scope ?? resource.scopes.joined(separator: " ")
        if !scope.isEmpty { items.append(URLQueryItem(name: "scope", value: scope)) }
        parts.queryItems = (parts.queryItems ?? []) + items
        // A plus sign in a query means a space to many servers, and URLComponents leaves it alone.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    /// The code from one callback request, checked against the attempt. A wrong or used state is refused.
    public static func code(callback path: String, attempt: Attempt) throws(Refusal) -> String {
        guard var parts = URLComponents(string: "http://127.0.0.1" + path), parts.path == callbackPath else {
            throw Refusal.malformed
        }
        // Many servers write a space as a plus sign.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        let items = parts.queryItems ?? []
        let state = items.first { $0.name == "state" }?.value
        guard let state, constantTimeEquals(state, attempt.state) else { throw Refusal.unknownState }
        if let error = items.first(where: { $0.name == "error" })?.value { throw Refusal.refused(error) }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw Refusal.malformed
        }
        return code
    }

    /// Two state values compared without telling how far they matched.
    public static func constantTimeEquals(_ one: String, _ other: String) -> Bool {
        let a = Array(one.utf8)
        let b = Array(other.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }

    // MARK: Tokens

    /// What a server knows Halo as.
    public struct Client: Codable, Equatable, Sendable {
        public var id: String
        /// Only when the server registers no client without one.
        public var secret: String?

        public init(id: String, secret: String? = nil) {
            self.id = id
            self.secret = secret
        }
    }

    public struct Tokens: Codable, Equatable, Sendable {
        public var access: String
        public var refresh: String?
        /// When the access token stops working. Nil means the server did not say.
        public var expires: Date?

        public init(access: String, refresh: String? = nil, expires: Date? = nil) {
            self.access = access
            self.refresh = refresh
            self.expires = expires
        }

        /// Whether it is worth refreshing before the next call. A minute of slack covers a slow request.
        public func isStale(now: Date) -> Bool {
            guard let expires else { return false }
            return expires.timeIntervalSince(now) < 60
        }
    }

    /// The form body that exchanges the code. It goes to the token endpoint and nowhere else.
    public static func codeExchange(
        code: String, attempt: Attempt, client: Client, resource: String
    ) -> Data {
        form([
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", attempt.redirect),
            ("client_id", client.id), ("client_secret", client.secret), ("code_verifier", attempt.verifier),
            ("resource", resource),
        ])
    }

    public static func refresh(token: String, client: Client, resource: String) -> Data {
        form([
            ("grant_type", "refresh_token"), ("refresh_token", token), ("client_id", client.id),
            ("client_secret", client.secret), ("resource", resource),
        ])
    }

    /// What Halo registers itself as, when the server offers registration: a client without a secret, unless the server
    /// takes none such.
    public static func registration(redirect: String, acceptsPublicClients: Bool) -> Data {
        Data(
            (#"{"client_name":"Halo","application_type":"native","redirect_uris":[\#(MCPJSON.text(redirect))],"#
                + #""grant_types":["authorization_code","refresh_token"],"response_types":["code"],"#
                + #""token_endpoint_auth_method":"\#(acceptsPublicClients ? "none" : "client_secret_post")"}"#).utf8)
    }

    public static func client(registration json: String) throws(Refusal) -> Client {
        guard let object = object(json), let id = object["client_id"] as? String, !id.isEmpty else {
            throw .malformed
        }
        return Client(id: id, secret: (object["client_secret"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    public static func tokens(_ json: String, now: Date) throws(Refusal) -> Tokens {
        guard let object = object(json) else { throw Refusal.malformed }
        if let error = object["error"] as? String { throw Refusal.refused(error) }
        guard let access = object["access_token"] as? String, !access.isEmpty else { throw Refusal.malformed }
        // Halo sends the token as a bearer and reads no other kind.
        if let type = object["token_type"] as? String, type.lowercased() != "bearer" { throw Refusal.malformed }
        let seconds = (object["expires_in"] as? Double) ?? (object["expires_in"] as? Int).map(Double.init)
        return Tokens(
            access: access, refresh: object["refresh_token"] as? String,
            expires: seconds.map { now.addingTimeInterval($0) })
    }

    private static func form(_ fields: [(String, String?)]) -> Data {
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let text = fields.compactMap { name, value in
            value?.addingPercentEncoding(withAllowedCharacters: allowed).map { "\(name)=\($0)" }
        }.joined(separator: "&")
        return Data(text.utf8)
    }

    private static func object(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
            let value = try? JSONSerialization.jsonObject(with: data, options: [])
        else { return nil }
        return value as? [String: Any]
    }
}
