import AppKit
import Testing
import XCTest
@testable import Probe
enum E: Error { case x }
@Suite(.serialized) @MainActor struct ProbeSuite {
    @Test(arguments: [1, 2]) func values(_ n: Int) async throws {
        let v: Int? = n
        #expect(try #require(v) == n)
        #expect([n].contains(n), "shown")
        #expect(throws: E.self) { throw E.x }
        #expect(NSApp != nil)
        await confirmation { $0() }
        #expect(ProcessInfo.processInfo.environment["PROBE"] == "yes")
    }
    @Test func known() { withKnownIssue { #expect(1 == 2) } }
    @Test(.enabled(if: false)) func skipped() {}
}
final class ProbeXCTest: XCTestCase {
    func testOne() async throws { XCTAssertEqual(try XCTUnwrap(1 as Int?), 1); measure {} }
}
