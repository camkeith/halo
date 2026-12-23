import Foundation
import HaloCore
import Testing

/// The wire of Halo's own MCP client: what it writes, what it reads and where it stops (add-agent-tools D12).
@Suite struct MCPMessagesTests {

    // MARK: What Halo writes

    @Test func theHandshakeNamesTheVersionHaloOffers() {
        let body = String(decoding: MCPOutgoing.initialize().body, as: UTF8.self)
        #expect(
            body == #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","#
                + #""capabilities":{},"clientInfo":{"name":"Halo","version":"1"}}}"#)
    }

    @Test func aNotificationCarriesNoID() {
        let body = String(decoding: MCPOutgoing.initialized().body, as: UTF8.self)
        #expect(body == #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(!body.contains("\"id\""))
    }

    @Test func aCallCarriesTheModelsOwnArgumentsUnchanged() {
        let arguments = #"{"title":"Harbor plan","text":"- [ ] ask Cameron"}"#
        let body = String(
            decoding: MCPOutgoing.toolsCall(id: 7, name: "create_issue", arguments: arguments).body, as: UTF8.self)
        #expect(body.contains(#""name":"create_issue""#))
        #expect(body.contains(#""arguments":\#(arguments)"#))
    }

    @Test func aCursorIsEscapedAndAnEmptyPageAsksForNone() {
        let withCursor = String(decoding: MCPOutgoing.toolsList(id: 3, cursor: #"a"b"#).body, as: UTF8.self)
        #expect(withCursor.contains(#""cursor":"a\"b""#))
        let first = String(decoding: MCPOutgoing.toolsList(id: 2, cursor: nil).body, as: UTF8.self)
        #expect(first.contains(#""params":{}"#))
    }

    @Test func everyControlCharacterIsEscapedInAStringHaloWrites() {
        #expect(MCPJSON.text("a\u{0}b\u{1f}c\u{7f}") == #""a\u0000b\u001fc\u007f""#)
        #expect(MCPJSON.text("line\nbreak\ttab\\slash\"quote") == #""line\nbreak\ttab\\slash\"quote""#)
    }

    // MARK: What Halo reads

    private static func read(_ json: String) throws -> [MCPIncoming] { try MCPIncoming.read(Data(json.utf8)) }

    @Test func aResultIsReadByItsID() throws {
        #expect(
            try Self.read(#"{"jsonrpc":"2.0","id":4,"result":{"tools":[]}}"#)
                == [.result(id: 4, json: #"{"tools":[]}"#)])
    }

    @Test func anErrorKeepsItsCodeAndWords() throws {
        #expect(
            try Self.read(#"{"jsonrpc":"2.0","id":4,"error":{"code":-32601,"message":"no such method"}}"#)
                == [.failure(id: 4, code: -32601, message: "no such method")])
    }

    @Test func aRequestFromTheServerIsToldApartFromANotification() throws {
        #expect(
            try Self.read(#"{"jsonrpc":"2.0","id":9,"method":"sampling/createMessage"}"#)
                == [.request(id: "9", method: "sampling/createMessage")])
        #expect(
            try Self.read(#"{"jsonrpc":"2.0","id":"a\"b","method":"roots/list"}"#)
                == [.request(id: #""a\"b""#, method: "roots/list")])
        #expect(
            try Self.read(#"{"jsonrpc":"2.0","method":"notifications/progress"}"#)
                == [.notification(method: "notifications/progress")])
    }

    /// Version 2025-03-26 may put a notification and the answer into one body.
    @Test func everyMessageOfABatchIsRead() throws {
        let batch =
            #"[{"jsonrpc":"2.0","method":"notifications/message"},{"jsonrpc":"2.0","id":2,"result":{"content":[]}}]"#
        #expect(
            try Self.read(batch)
                == [.notification(method: "notifications/message"), .result(id: 2, json: #"{"content":[]}"#)])
        #expect(throws: MCPFailure.malformed) { try Self.read("[]") }
    }

    @Test func aServersPingIsAnsweredAndEverythingElseIsRefused() {
        #expect(
            String(decoding: MCPIncoming.answer(id: "9", method: "sampling/createMessage"), as: UTF8.self)
                == #"{"jsonrpc":"2.0","id":9,"error":{"code":-32601,"message":"method not found"}}"#)
        #expect(
            String(decoding: MCPIncoming.answer(id: #""p1""#, method: "ping"), as: UTF8.self)
                == #"{"jsonrpc":"2.0","id":"p1","result":{}}"#)
    }

    /// JSONSerialization ends the app when it has to write a bare string, number or null. A server chooses this value.
    @Test(arguments: [#""text""#, "1", "null", "true", "[]"])
    func aResultThatIsNoObjectIsMalformedAndDoesNotEndTheApp(result: String) {
        #expect(throws: MCPFailure.malformed) { try Self.read(#"{"jsonrpc":"2.0","id":1,"result":\#(result)}"#) }
    }

    @Test func aMessageWithoutTheVersionOrAnIDIsMalformed() {
        for json in [
            #"{"id":1,"result":{}}"#, #"{"jsonrpc":"2.0","result":{}}"#, "not json", #"{"jsonrpc":"2.0","id":1}"#, "",
        ] {
            #expect(throws: MCPFailure.malformed) { try Self.read(json) }
        }
    }

    // MARK: How far a call came

    @Test func onlyACertainFailureSaysThatNothingLeft() {
        let notSent: [MCPFailure] = [.notReached, .offline, .notStarted]
        let answered: [MCPFailure] = [
            .needsSignIn(challenge: nil), .rejected(status: 403), .redirected, .sessionExpired,
            .server(code: 1, message: ""),
        ]
        let unknown: [MCPFailure] = [
            .rejected(status: 502), .timedOut, .cancelled, .dropped, .malformed, .tooLarge, .unknownVersion,
        ]
        #expect(notSent.allSatisfy { $0.reach == .notSent })
        #expect(answered.allSatisfy { $0.reach == .answered })
        #expect(unknown.allSatisfy { $0.reach == .unknown })
        // An error nobody planned for may have come after the request left.
        #expect(MCPFailure(CocoaError(.fileNoSuchFile)).reach == .unknown)
        #expect(MCPFailure(CancellationError()) == .cancelled)
    }

    // MARK: Event streams

    @Test func eventsAreReadAsTheyArriveAndOnlyTheirDataIsKept() throws {
        var stream = MCPEventStream()
        var payloads = try stream.read(Data(": a comment\nevent: message\ndata: {\"a\":1}\n\n".utf8))
        #expect(payloads.map { String(decoding: $0, as: UTF8.self) } == [#"{"a":1}"#])
        // One event split over two reads, with its data on two lines.
        payloads = try stream.read(Data("data: {\"b\":".utf8))
        #expect(payloads.isEmpty)
        payloads = try stream.read(Data("2}\n\n".utf8))
        #expect(payloads.map { String(decoding: $0, as: UTF8.self) } == [#"{"b":2}"#])
    }

    @Test func aStreamThatEndsWithoutABlankLineStillGivesItsLastEvent() throws {
        var stream = MCPEventStream()
        #expect(try stream.read(Data("data: {\"a\":1}\n".utf8)).isEmpty)
        #expect(stream.finish().map { String(decoding: $0, as: UTF8.self) } == #"{"a":1}"#)
        #expect(stream.finish() == nil)
    }

    @Test func aStreamStopsAtItsLimit() {
        var stream = MCPEventStream(limit: 32)
        #expect(throws: MCPFailure.tooLarge) { try stream.read(Data(String(repeating: "x", count: 64).utf8)) }
    }

    @Test func carriageReturnsEndALineToo() throws {
        var stream = MCPEventStream()
        let payloads = try stream.read(Data("data: one\r\n\r\ndata: two\r\r".utf8))
        #expect(payloads.map { String(decoding: $0, as: UTF8.self) } == ["one", "two"])
    }

    /// The two halves of one line end can arrive in two pieces.
    @Test func aLineEndSplitOverTwoReadsIsOneLineEnd() throws {
        var stream = MCPEventStream()
        #expect(try stream.read(Data("data: one\r".utf8)).isEmpty)
        #expect(
            try stream.read(Data("\ndata: two\r\n\r".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["one\ntwo"])
        #expect(try stream.read(Data("\n".utf8)).isEmpty)
        #expect(stream.finish() == nil)
    }

    /// The specification tells servers to begin with an event that has an id and no data.
    @Test func theEmptyFirstEventIsNoMessage() throws {
        var stream = MCPEventStream()
        #expect(try stream.read(Data("id: 1\ndata:\n\n".utf8)).isEmpty)
        #expect(try stream.read(Data("data\ndatabase: x\n\n".utf8)).isEmpty)
    }

    /// The first reader copied what was left after every line, so a megabyte of empty lines took minutes.
    @Test(.timeLimit(.minutes(1))) func aMegabyteOfEmptyLinesIsReadAtOnce() throws {
        var stream = MCPEventStream()
        #expect(try stream.read(Data(repeating: UInt8(ascii: "\n"), count: MCPProtocol.answerBytes)).isEmpty)
        var reader = MCPProgramPlan.LineReader()
        #expect(try reader.read(Data(repeating: UInt8(ascii: "\n"), count: MCPProtocol.answerBytes)).isEmpty)
    }
}
