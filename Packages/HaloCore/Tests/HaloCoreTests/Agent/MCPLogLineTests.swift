import Foundation
import HaloCore
import Testing

/// Connected tools log counts, codes and milliseconds only (add-agent-tools D16).
@Suite struct MCPLogLineTests {
    @Test func everyLineHoldsOnlyNumbersAndCodes() {
        let lines = [
            MCPLogLine.connect(ok: true, milliseconds: 412),
            MCPLogLine.call(ok: false, milliseconds: 60_000, reason: MCPFailure.timedOut.code),
            MCPLogLine.tools(count: 24, withheld: 2),
            MCPLogLine.card(.declined),
            MCPLogLine.program(started: true, milliseconds: 15_300),
            MCPLogLine.programEnded(code: -1, killed: true),
            MCPLogLine.signIn(ok: false, reason: "state"),
        ]
        #expect(
            lines == [
                "mcp connect ok=1 ms=412",
                "mcp call ok=0 ms=60000 reason=timedOut",
                "mcp tools count=24 withheld=2",
                "mcp card end=declined",
                "mcp program started=1 ms=15300",
                "mcp program ended code=-1 killed=1",
                "mcp sign-in ok=0 reason=state",
            ])
    }

    @Test func aNegativeDurationNeverReachesALine() {
        #expect(MCPLogLine.connect(ok: false, milliseconds: -5) == "mcp connect ok=0 ms=0")
        #expect(MCPLogLine.tools(count: -1, withheld: -2) == "mcp tools count=0 withheld=0")
    }

    @Test func aCallThatWorkedCarriesNoReason() {
        #expect(MCPLogLine.call(ok: true, milliseconds: 90) == "mcp call ok=1 ms=90 reason=none")
    }

    /// A failure's code is the only thing a log line may take from it: never a server's words.
    @Test func everyFailureHasAShortCodeAndNoWords() {
        let codes = [
            MCPFailure.unknownVersion, .sessionExpired, .needsSignIn(challenge: "Bearer realm=\"secret\""),
            .rejected(status: 500), .redirected, .tooLarge, .malformed, .timedOut, .cancelled,
            .server(code: -1, message: "a server's words"), .notStarted, .notReached, .offline, .dropped,
        ].map(\.code)
        #expect(Set(codes).count == codes.count)
        for code in codes {
            #expect(code.allSatisfy { $0.isLetter })
        }
    }
}
