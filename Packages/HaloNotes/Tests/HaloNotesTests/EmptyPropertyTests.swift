import Testing

@testable import HaloNotes

/// A property with an empty value, as Obsidian writes for a field left blank, stopped the app with "Index out of range".
@Suite struct EmptyPropertyTests {
    @Test(arguments: [
        ("description: \"\"", PropertyType.text), ("description: ''", .text), ("aliasOf: [\"\"]", .list),
        ("see:\n  - \n  - \"[[Plan]]\"", .list),
        ("see:\n  - \"\"", .list), ("see:\n  - \"\"\n  - \"[[Plan]]\"", .list), ("see: \"[[Plan]]\"", .link),
    ])
    func anEmptyValueHasAType(property: String, type: PropertyType) {
        let note = HaloMarkdown.parse("---\n\(property)\n---\nHello [[Plan]]")
        #expect(note.properties.first?.inferredType == type)
        #expect(note.links.map(\.target).contains("Plan"))
    }

    @Test func anEmptyValueFitsWhatItCan() {
        #expect(!PropertyType.link.fits(.scalar("")))
        #expect(!PropertyType.link.fits(.list([""])))
        #expect(PropertyType.text.fits(.scalar("")))
    }
}
