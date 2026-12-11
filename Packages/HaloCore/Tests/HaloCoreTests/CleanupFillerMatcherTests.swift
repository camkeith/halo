import Testing

@testable import HaloCore

struct CleanupFillerMatcherTests {
    @Test(arguments: [
        ("m", "a?m+", true),
        ("ammm", "a?m+", true),
        ("xmmm", "a?m+", false),
        ("mm", "a+m+", false),
        ("a", "a+m+", false),
        ("", "a?", true),
        ("", "a+", false),
        ("e\u{301}é", "é+", true),
        ("🇫🇷🇫🇷m", "🇫🇷+m", true),
        ("🇫🇷", "🇵🇹+", false),
    ])
    func requiredAndOptionalCharacters(word: String, pattern: String, expected: Bool) {
        #expect(CleanupLanguageRules.matches(Array(word), pattern: Array(pattern)) == expected)
    }
}
