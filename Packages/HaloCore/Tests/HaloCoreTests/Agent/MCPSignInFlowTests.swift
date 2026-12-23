import CryptoKit
import Foundation
import HaloCore
import Testing

/// Sign in with the browser: PKCE, the one-time state and where a token may go (add-agent-tools D12, slice 6).
@Suite struct MCPSignInFlowTests {
    private static let attempt = MCPSignInFlow.Attempt(
        verifier: "verifier-one", state: "state-one", redirect: "http://127.0.0.1:52345/callback")

    private static let client = MCPSignInFlow.Client(id: "client-1")
    private static let resource = MCPSignInFlow.Resource(
        identifier: "https://mcp.example.org/v1", issuer: "https://auth.example.org", scopes: ["a", "b"])

    private static func metadata(
        issuer: String = "https://auth.example.org", authorization: String? = nil, token: String? = nil,
        registration: String? = nil, methods: String = #","code_challenge_methods_supported":["S256"]"#
    ) -> String {
        let authorization = authorization ?? issuer + "/authorize"
        let token = token ?? issuer + "/token"
        let registrationPart = registration.map { #","registration_endpoint":\#(MCPJSON.text($0))"# } ?? ""
        return #"{"issuer":\#(MCPJSON.text(issuer)),"authorization_endpoint":\#(MCPJSON.text(authorization)),"#
            + #""token_endpoint":\#(MCPJSON.text(token))\#(registrationPart)\#(methods)}"#
    }

    // MARK: PKCE

    @Test func theChallengeIsTheSHA256OfTheVerifierInBase64URL() {
        let expected = MCPSignInFlow.base64URL(Data(SHA256.hash(data: Data("verifier-one".utf8))))
        #expect(Self.attempt.challenge == expected)
        #expect(!expected.contains("+") && !expected.contains("/") && !expected.contains("="))
    }

    @Test func everyAttemptMakesItsOwnVerifierAndState() {
        let one = MCPSignInFlow.attempt(port: 1234)
        let other = MCPSignInFlow.attempt(port: 1234)
        #expect(one.verifier != other.verifier && one.state != other.state)
        #expect(one.redirect == "http://127.0.0.1:1234/callback")
        #expect(one.verifier.count >= 43 && one.verifier.count <= 128)
    }

    // MARK: Metadata

    /// As Linear and GitHub send them (2026-12-21).
    @Test func theChallengeNamesTheMetadataAndTheScopes() {
        let linear = MCPSignInFlow.Challenge(
            #"Bearer realm="OAuth", resource_metadata="https://mcp.example.org/.well-known/x", scope="read write""#)
        #expect(linear.metadata == "https://mcp.example.org/.well-known/x" && linear.scope == "read write")
        let plain = MCPSignInFlow.Challenge(#"Bearer error="invalid", resource_metadata=https://a.example/x, scope="""#)
        #expect(plain.metadata == "https://a.example/x" && plain.scope == nil)
        #expect(MCPSignInFlow.Challenge(nil) == MCPSignInFlow.Challenge("Bearer"))
        // A name that only ends in "scope" is another parameter.
        #expect(MCPSignInFlow.Challenge(#"Bearer noscope="x""#).scope == nil)
    }

    @Test func theMetadataIsLookedForInTheOrderOfTheSpecification() throws {
        let none = MCPSignInFlow.Challenge(nil)
        #expect(
            try MCPSignInFlow.resourceMetadataAddresses(server: "https://mcp.example.org/v1/mcp/", challenge: none) == [
                "https://mcp.example.org/.well-known/oauth-protected-resource/v1/mcp",
                "https://mcp.example.org/.well-known/oauth-protected-resource",
            ])
        #expect(
            try MCPSignInFlow.resourceMetadataAddresses(server: "https://mcp.example.org", challenge: none)
                == ["https://mcp.example.org/.well-known/oauth-protected-resource"])
        #expect(
            try MCPSignInFlow.serverMetadataAddresses(issuer: "https://auth.example.org/tenant1") == [
                "https://auth.example.org/.well-known/oauth-authorization-server/tenant1",
                "https://auth.example.org/.well-known/openid-configuration/tenant1",
                "https://auth.example.org/tenant1/.well-known/openid-configuration",
            ])
        #expect(try MCPSignInFlow.serverMetadataAddresses(issuer: "https://auth.example.org/").count == 2)
    }

    @Test func aChallengeCannotSendHaloToAnotherServer() {
        #expect(throws: MCPSignInFlow.Refusal.foreignOrigin) {
            try MCPSignInFlow.resourceMetadataAddresses(
                server: "https://mcp.example.org/v1",
                challenge: MCPSignInFlow.Challenge(#"Bearer resource_metadata="https://elsewhere.example/x""#))
        }
    }

    @Test func theResourceNamesItsAuthorizationServerAndItsScopes() throws {
        let json =
            #"{"resource":"https://mcp.example.org/v1","authorization_servers":["https://auth.example.org"],"#
            + #""scopes_supported":["a","b"]}"#
        #expect(try MCPSignInFlow.resource(metadata: json, server: "https://mcp.example.org/v1") == Self.resource)
        #expect(
            MCPSignInFlow.Resource(withoutMetadata: "https://mcp.example.org/v1")
                == MCPSignInFlow.Resource(identifier: "https://mcp.example.org/v1", issuer: "https://mcp.example.org"))
    }

    @Test func metadataForAnotherResourceIsRefused() {
        let json = #"{"resource":"https://other.example.org","authorization_servers":["https://auth.example.org"]}"#
        #expect(throws: MCPSignInFlow.Refusal.foreignOrigin) {
            try MCPSignInFlow.resource(metadata: json, server: "https://mcp.example.org/v1")
        }
        #expect(throws: MCPSignInFlow.Refusal.malformed) {
            try MCPSignInFlow.resource(
                metadata: #"{"authorization_servers":["https://auth.example.org"]}"#,
                server: "https://mcp.example.org/v1")
        }
    }

    /// Vercel and Figma keep an endpoint on another host than their issuer (2026-12-21).
    @Test func anEndpointMayBeOnAnotherHostButNotWithoutHTTPS() throws {
        let issuer = "https://auth.example.org"
        #expect(
            try MCPSignInFlow.endpoints(
                metadata: Self.metadata(token: "https://api.example.org/token"), issuer: issuer
            ).token == "https://api.example.org/token")
        #expect(throws: MCPSignInFlow.Refusal.malformed) {
            try MCPSignInFlow.endpoints(metadata: Self.metadata(token: "http://auth.example.org/token"), issuer: issuer)
        }
        // Metadata that speaks for another issuer is refused.
        #expect(throws: MCPSignInFlow.Refusal.foreignOrigin) {
            try MCPSignInFlow.endpoints(metadata: Self.metadata(), issuer: "https://other.example.org")
        }
    }

    @Test(arguments: [#","code_challenge_methods_supported":["plain"]"#, ""])
    func aServerThatListsNoS256IsRefused(methods: String) {
        #expect(throws: MCPSignInFlow.Refusal.malformed) {
            try MCPSignInFlow.endpoints(metadata: Self.metadata(methods: methods), issuer: "https://auth.example.org")
        }
    }

    @Test func registrationIsReadWhenTheServerOffersIt() throws {
        let endpoints = try MCPSignInFlow.endpoints(
            metadata: Self.metadata(registration: "https://auth.example.org/register"),
            issuer: "https://auth.example.org")
        #expect(endpoints.registration == "https://auth.example.org/register" && endpoints.acceptsPublicClients)
        let secret = try MCPSignInFlow.endpoints(
            metadata: Self.metadata(
                methods: #","code_challenge_methods_supported":["S256"],"#
                    + #""token_endpoint_auth_methods_supported":["client_secret_post"]"#),
            issuer: "https://auth.example.org")
        #expect(secret.registration == nil && !secret.acceptsPublicClients)
    }

    // MARK: The browser

    @Test func theAddressTheBrowserOpensCarriesPKCEAndTheResource() throws {
        let endpoints = try MCPSignInFlow.endpoints(metadata: Self.metadata(), issuer: "https://auth.example.org")
        func values(_ challenge: String?) throws -> (url: URL, items: [String: String]) {
            let url = try #require(
                MCPSignInFlow.authorizationURL(
                    endpoints, attempt: Self.attempt, client: Self.client, resource: Self.resource,
                    challenge: MCPSignInFlow.Challenge(challenge)))
            let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return (
                url, Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } }) { _, last in last }
            )
        }
        let (url, plain) = try values(nil)
        #expect(plain["client_id"] == "client-1" && plain["scope"] == "a b")
        // The challenge's own scopes come first.
        #expect(try url != values(#"Bearer scope="c""#).url && values(#"Bearer scope="c""#).items["scope"] == "c")
        #expect(plain["response_type"] == "code")
        #expect(plain["code_challenge_method"] == "S256")
        #expect(plain["code_challenge"] == Self.attempt.challenge)
        #expect(plain["state"] == Self.attempt.state)
        #expect(plain["redirect_uri"] == Self.attempt.redirect)
        #expect(plain["resource"] == "https://mcp.example.org/v1")
        // The verifier itself never goes to the browser.
        #expect(!url.absoluteString.contains(Self.attempt.verifier))
    }

    // MARK: The callback

    @Test func theCodeComesBackWithTheRightState() throws {
        #expect(try MCPSignInFlow.code(callback: "/callback?code=abc&state=state-one", attempt: Self.attempt) == "abc")
    }

    @Test func aWrongOrMissingStateIsRefused() {
        #expect(throws: MCPSignInFlow.Refusal.unknownState) {
            try MCPSignInFlow.code(callback: "/callback?code=abc&state=other", attempt: Self.attempt)
        }
        #expect(throws: MCPSignInFlow.Refusal.unknownState) {
            try MCPSignInFlow.code(callback: "/callback?code=abc", attempt: Self.attempt)
        }
        // A state that is a prefix of the right one is refused, and no answer says how far it matched.
        #expect(throws: MCPSignInFlow.Refusal.unknownState) {
            try MCPSignInFlow.code(callback: "/callback?code=abc&state=state-on", attempt: Self.attempt)
        }
    }

    @Test func anotherPathIsNotTheCallback() {
        #expect(throws: MCPSignInFlow.Refusal.malformed) {
            try MCPSignInFlow.code(callback: "/other?code=abc&state=state-one", attempt: Self.attempt)
        }
    }

    @Test func anErrorFromTheServerComesBackAsItsOwnRefusal() {
        #expect(throws: MCPSignInFlow.Refusal.refused("access_denied")) {
            try MCPSignInFlow.code(callback: "/callback?error=access_denied&state=state-one", attempt: Self.attempt)
        }
    }

    @Test func constantTimeComparisonStillTellsThemApart() {
        #expect(MCPSignInFlow.constantTimeEquals("abc", "abc"))
        #expect(!MCPSignInFlow.constantTimeEquals("abc", "abd"))
        #expect(!MCPSignInFlow.constantTimeEquals("abc", "ab"))
    }

    // MARK: Tokens

    @Test func theCodeExchangeCarriesTheVerifierAndNothingElse() {
        let body = String(
            decoding: MCPSignInFlow.codeExchange(
                code: "a b", attempt: Self.attempt, client: Self.client, resource: "https://mcp.example.org/v1"),
            as: UTF8.self)
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("code=a%20b"))
        #expect(body.contains("code_verifier=verifier-one"))
        #expect(body.contains("resource=https%3A%2F%2Fmcp.example.org%2Fv1"))
        #expect(!body.contains("client_secret"))
    }

    @Test func aRefreshAsksWithTheRefreshTokenOnly() {
        let body = String(
            decoding: MCPSignInFlow.refresh(
                token: "r1", client: MCPSignInFlow.Client(id: "client-1", secret: "s+1"),
                resource: "https://mcp.example.org/v1"), as: UTF8.self)
        #expect(body.contains("client_secret=s%2B1"))
        #expect(body.contains("grant_type=refresh_token") && body.contains("refresh_token=r1"))
        #expect(!body.contains("code_verifier"))
    }

    @Test func haloRegistersAsAPublicClientWithOneRedirect() {
        let body = String(
            decoding: MCPSignInFlow.registration(redirect: Self.attempt.redirect, acceptsPublicClients: true),
            as: UTF8.self)
        #expect(body.contains(#""token_endpoint_auth_method":"none""#))
        #expect(body.contains(#""redirect_uris":["http://127.0.0.1:52345/callback"]"#))
    }

    @Test func tokensAreReadWithTheirExpiry() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let tokens = try MCPSignInFlow.tokens(
            #"{"access_token":"a1","refresh_token":"r1","expires_in":3600,"token_type":"Bearer"}"#, now: now)
        #expect(tokens.access == "a1" && tokens.refresh == "r1")
        #expect(tokens.expires == now.addingTimeInterval(3_600))
        #expect(!tokens.isStale(now: now))
        #expect(tokens.isStale(now: now.addingTimeInterval(3_600)))
    }

    @Test func aTokenOfAnotherKindOrAnErrorIsRefused() {
        let now = Date()
        #expect(throws: MCPSignInFlow.Refusal.malformed) {
            try MCPSignInFlow.tokens(#"{"access_token":"a1","token_type":"mac"}"#, now: now)
        }
        #expect(throws: MCPSignInFlow.Refusal.refused("invalid_grant")) {
            try MCPSignInFlow.tokens(#"{"error":"invalid_grant"}"#, now: now)
        }
        #expect(throws: MCPSignInFlow.Refusal.malformed) { try MCPSignInFlow.tokens("{}", now: now) }
    }

    @Test func aTokenWithoutAnExpiryIsNeverCalledStale() throws {
        let tokens = try MCPSignInFlow.tokens(#"{"access_token":"a1"}"#, now: Date())
        #expect(tokens.expires == nil)
        #expect(!tokens.isStale(now: Date(timeIntervalSinceNow: 1_000_000)))
    }

    @Test func aClientIsReadFromRegistrationWithItsSecretWhenItGotOne() throws {
        #expect(try MCPSignInFlow.client(registration: #"{"client_id":"c1"}"#) == MCPSignInFlow.Client(id: "c1"))
        #expect(
            try MCPSignInFlow.client(registration: #"{"client_id":"c1","client_secret":"s"}"#)
                == MCPSignInFlow.Client(id: "c1", secret: "s"))
        #expect(throws: MCPSignInFlow.Refusal.malformed) {
            try MCPSignInFlow.client(registration: #"{"client_id":""}"#)
        }
    }

    // MARK: What is kept

    @Test func everyKindOfSecretSurvivesTheKeychain() throws {
        let session = MCPSecret.Session(
            tokens: MCPSignInFlow.Tokens(access: "a", refresh: "r", expires: Date(timeIntervalSince1970: 5)),
            client: Self.client, tokenEndpoint: "https://auth.example.org/token", resource: "https://mcp.example.org/v1"
        )
        for secret in [
            MCPSecret.token("t"), .session(session), .variables([.init(name: "KEY", value: "v", isSecret: true)]),
        ] {
            #expect(try JSONDecoder().decode(MCPSecret.self, from: JSONEncoder().encode(secret)) == secret)
        }
        #expect(MCPSecret.isUsableToken("lin_api_1") && !MCPSecret.isUsableToken("a b") && !MCPSecret.isUsableToken(""))
        #expect(!MCPSecret.isUsableToken("a\r\nX-Other: 1"))
    }

    // MARK: The switch

    @Test func thisBuildOffersNothingAndProgramsNeedACheckedVersion() {
        #expect(!ConnectedToolsOffer.isEnabled)
        for major in 26...30 { #expect(!ConnectedToolsOffer.programs(macOS: major, isAppStore: false)) }
        #expect(ConnectedToolsOffer.programs(macOS: 26, isAppStore: false, checked: [26]))
        #expect(!ConnectedToolsOffer.programs(macOS: 27, isAppStore: false, checked: [26]))
        #expect(!ConnectedToolsOffer.programs(macOS: 26, isAppStore: true, checked: [26]))
        #expect(!ConnectedToolsOffer.signIn(isAppStore: true) && ConnectedToolsOffer.signIn(isAppStore: false))
    }
}
