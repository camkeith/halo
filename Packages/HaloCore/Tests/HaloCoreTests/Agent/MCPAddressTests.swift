import Foundation
import HaloCore
import Testing

/// Where a server may be reached, and where a token may be sent (add-agent-tools D12).
@Suite struct MCPAddressTests {
    @Test func onlyHTTPSWithoutCredentialsIsAccepted() {
        #expect(MCPAddress.valid("https://mcp.example.org/v1") != nil)
        #expect(MCPAddress.valid("https://mcp.example.org/v1?tenant=a") != nil)
        #expect(MCPAddress.valid("http://mcp.example.org/v1") == nil)
        #expect(MCPAddress.valid("https://cameron:secret@mcp.example.org/v1") == nil)
        #expect(MCPAddress.valid("https://mcp.example.org/v1#part") == nil)
        #expect(MCPAddress.valid("https:///v1") == nil)
        #expect(MCPAddress.valid("not an address") == nil)
        #expect(MCPAddress.valid("  https://mcp.example.org/v1  ") != nil)
    }

    @Test func theOriginIsSchemeHostAndPort() {
        #expect(MCPAddress.origin("https://MCP.Example.ORG/v1") == "https://mcp.example.org")
        #expect(MCPAddress.origin("https://mcp.example.org:8443/v1") == "https://mcp.example.org:8443")
        #expect(MCPAddress.origin("https://mcp.example.org:443/v1") == "https://mcp.example.org")
        #expect(MCPAddress.origin("http://mcp.example.org") == nil)
    }

    @Test func aTokenStaysWithItsOwnOrigin() {
        #expect(MCPAddress.sameOrigin("https://a.example.org/one", "https://a.example.org/two"))
        #expect(!MCPAddress.sameOrigin("https://a.example.org", "https://b.example.org"))
        #expect(!MCPAddress.sameOrigin("https://a.example.org", "https://a.example.org:8443"))
        #expect(!MCPAddress.sameOrigin("https://a.example.org", "not an address"))
    }
}
