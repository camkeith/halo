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
        ("", "", true),
        ("a", "", false),
        ("b", "a?b?", true),
        ("", "a?b?", true),
        ("aa", "a?a+", true),
        ("aa", "a+a", true),
        ("e\u{301}é", "é+", true),
        ("🇫🇷🇫🇷m", "🇫🇷+m", true),
        ("🇫🇷", "🇵🇹+", false),
    ])
    func requiredAndOptionalCharacters(word: String, pattern: String, expected: Bool) {
        #expect(CleanupLanguageRules.matches(Array(word), pattern: Array(pattern)) == expected)
        #expect(CleanupLanguageRules.FillerPatterns([pattern]).contains(word) == expected)
    }
}
