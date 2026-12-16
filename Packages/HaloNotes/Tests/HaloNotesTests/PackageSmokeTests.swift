import HaloNotes
import Markdown
import Testing

@Suite struct PackageSmokeTests {
    @Test func parsesAHeading() throws {
        let document = Document(parsing: "# Hi")
        let heading = try #require(document.child(at: 0) as? Heading)
        #expect(heading.level == 1)
        #expect(heading.plainText == "Hi")
        #expect(HaloNotes.profileVersion == 1)
    }
}
