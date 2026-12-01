import Foundation
import HaloCore
import Testing

@Suite struct ContractTests {
    @Test func pingReplyJSONRoundTrip() throws {
        let reply = PingReply(kind: .llm, version: "1.2.3", build: "45", processID: 678)
        #expect(try PingReply(jsonData: reply.jsonData()) == reply)
    }

    @Test func serviceNamesDeriveFromMainBundleIdentifier() {
        let app = "io.github.camkeith.halo"
        #expect(ServiceKind.speech.serviceName(forMainBundleIdentifier: app) == "io.github.camkeith.halo.speech")
        #expect(ServiceKind.llm.serviceName(forMainBundleIdentifier: app) == "io.github.camkeith.halo.llm")
    }
}
