import Foundation
import HaloCore
import Testing

/// The cleanup model's request shape is pinned (add-personalization D7, CLAUDE.md section 3): a field added to it
/// fails this test, so a glossary, screen text or caret context can never ride along.
@Suite struct CleanupRequestShapeTests {
    @Test func theRequestEncodesExactlyTextControlAndDeadline() throws {
        let request = CleanupModelRequest(
            text: "send it to Siobhan", control: CleanupControl(style: .standard, lists: true, email: false),
            deadlineMilliseconds: 250)
        let object = try #require(
            try JSONSerialization.jsonObject(with: try request.jsonData()) as? [String: Any])
        #expect(Set(object.keys) == ["text", "control", "deadlineMilliseconds"])
    }
}
