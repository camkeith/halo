import HaloCore
import Testing

@Suite struct CasingPassTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var before: String
        var after = ""
        var text: String
        var expected: String
        var language = DictationLanguage.en
        var style = CleanupStyle.standard
        var mode = CasingPass.Mode.full

        var testDescription: String { "\(language) [\(before)|\(after)] \(text)" }
    }

    static let cases: [Case] = [
        // Spec scenarios.
        Case(before: "We should ", text: "The launch moved.", expected: "the launch moved."),
        Case(before: "", after: " is the right call", text: "Shipping Friday.", expected: "Shipping Friday"),
        Case(before: "Ask ", text: "Siobhan about it.", expected: "Siobhan about it."),
        // Leading space and sentence starts.
        Case(before: "", text: "the launch moved.", expected: "The launch moved."),
        Case(before: "We should", text: "The launch moved.", expected: " the launch moved."),
        Case(before: "Done.", text: "the next step is QA.", expected: " The next step is QA."),
        Case(before: "Ready? ", text: "yes we are.", expected: "Yes we are."),
        Case(before: "Great!", text: "thanks all.", expected: " Thanks all."),
        Case(before: "Well\u{2026} ", text: "maybe.", expected: "Maybe."),
        Case(before: "Hi team,\n", text: "the build passed.", expected: "The build passed."),
        Case(before: "   ", text: "hello there.", expected: "Hello there."),
        // Protected words.
        Case(before: "so ", text: "I think so.", expected: "I think so."),
        Case(before: "and ", text: "I'm in.", expected: "I'm in."),
        Case(before: "we told ", text: "NASA about it.", expected: "NASA about it."),
        Case(before: "", text: "iPhone sales grew.", expected: "iPhone sales grew."),
        Case(before: "Note. ", text: "macOS is updated.", expected: "macOS is updated."),
        Case(before: "Thanks ", text: "Will Turner.", expected: "Will Turner."),
        // Continuation after the caret.
        Case(before: "", after: "and more", text: "Apples.", expected: "Apples "),
        Case(before: "Buy ", after: " 3 more", text: "Milk.", expected: "Milk"),
        Case(before: "", after: " Then we left.", text: "We arrived.", expected: "We arrived."),
        Case(before: "We ship ", after: ". Done", text: "Friday.", expected: "Friday"),
        Case(before: "", after: ", then", text: "Yes.", expected: "Yes"),
        Case(before: "", after: "(maybe)", text: "Soon.", expected: "Soon "),
        // Quotes, colons, semicolons, commas and dashes.
        Case(before: "Done. \"", text: "the plan works.", expected: "The plan works."),
        Case(before: "He said \"", text: "Siobhan wins.", expected: "Siobhan wins."),
        Case(before: "Note: ", text: "The build passed.", expected: "the build passed."),
        Case(before: "It works; ", text: "The tests pass.", expected: "the tests pass."),
        Case(before: "Yes, ", text: "We can.", expected: "we can."),
        Case(before: "Ready - ", text: "The demo is set.", expected: "the demo is set."),
        // Emoji continue the sentence.
        Case(before: "Great job \u{1F389} ", text: "The demo went well.", expected: "the demo went well."),
        Case(before: "Nice \u{1F389}", text: "thanks.", expected: " thanks."),
        // Bullets.
        Case(before: "- ", text: "buy milk", expected: "Buy milk"),
        Case(before: "* ", text: "call Sam", expected: "Call Sam"),
        Case(before: "1. ", text: "ship it", expected: "Ship it"),
        Case(before: "Todo:\n- ", text: "fix tests", expected: "Fix tests"),
        // CJK.
        Case(before: "会議は", text: "Friday.", expected: "Friday."),
        Case(before: "Notes", text: "東京に行く", expected: "東京に行く"),
        Case(before: "今日は", text: "晴れです", expected: "晴れです", language: .ja),
        Case(before: "Memo", text: "晴れ", expected: "晴れ", language: .ja),
        Case(before: "你好", text: "世界", expected: "世界", language: .zh),
        // Code, mentions and currency.
        Case(before: "let x =", text: "Foo", expected: " Foo", mode: .spacingOnly),
        Case(before: "print(", text: "The value", expected: "The value", mode: .spacingOnly),
        Case(before: "We should ", text: "The launch moved.", expected: "The launch moved.", mode: .spacingOnly),
        Case(before: "", after: "is it", text: "Done.", expected: "Done.", mode: .spacingOnly),
        Case(before: "ping @", text: "sam about it", expected: "sam about it"),
        Case(before: "#", text: "launch", expected: "launch"),
        Case(before: "$", text: "50 total", expected: "50 total"),
        Case(before: "growth 50", text: "% this year", expected: "% this year"),
        Case(before: "(see above", text: ") then", expected: ") then"),
        // Style.
        Case(before: "", text: "sounds good", expected: "sounds good", style: .veryCasual),
        Case(before: "Done. ", text: "Sounds good", expected: "Sounds good", style: .veryCasual),
        Case(before: "so ", text: "The plan works", expected: "the plan works", style: .veryCasual),
        // German.
        Case(before: "Wir haben ein ", text: "Meeting morgen.", expected: "Meeting morgen.", language: .de),
        Case(before: "Ich glaube, ", text: "Sie haben recht.", expected: "Sie haben recht.", language: .de),
        Case(before: "Er kam ", text: "Die Woche.", expected: "Die Woche.", language: .de),
        Case(before: "", text: "wir treffen uns.", expected: "Wir treffen uns.", language: .de),
        // French, Spanish, Portuguese, Italian, Dutch.
        Case(before: "Je pense ", text: "Le projet avance.", expected: "le projet avance.", language: .fr),
        Case(before: "", text: "Vraiment?", expected: "Vraiment\u{202F}?", language: .fr),
        Case(before: "Il a dit ", text: "«oui»", expected: "«\u{202F}oui\u{202F}»", language: .fr),
        Case(before: "", text: "À 10:30 alors", expected: "À 10:30 alors", language: .fr),
        Case(before: "Voir ", text: "https://exemple.fr", expected: "https://exemple.fr", language: .fr),
        Case(
            before: "", text: "Note : oui ; non !", expected: "Note\u{202F}: oui\u{202F}; non\u{202F}!", language: .fr),
        Case(before: "Creo que ", text: "El proyecto avanza.", expected: "el proyecto avanza.", language: .es),
        Case(before: "Acho que ", text: "O projeto avança.", expected: "o projeto avança.", language: .pt),
        Case(before: "Penso che ", text: "Il progetto va.", expected: "il progetto va.", language: .it),
        Case(before: "", text: "ijsland is mooi.", expected: "IJsland is mooi.", language: .nl),
        Case(before: "Ik denk dat ", text: "De trein komt.", expected: "de trein komt.", language: .nl),
        Case(before: "We gaan naar ", text: "IJsland.", expected: "IJsland.", language: .nl),
        // Scripts with their own spacing.
        Case(before: "안녕하세요", text: "반갑습니다", expected: " 반갑습니다"),
        Case(before: "هل أنت مستعد", text: "\u{061F}", expected: "\u{061F}"),
        Case(before: "نعم", text: "\u{060C} لا", expected: "\u{060C} لا"),
        Case(before: "नमस्ते", text: "\u{0964}", expected: "\u{0964}"),
    ]

    @Test(arguments: cases)
    func casing(_ testCase: Case) {
        let context = CaretContext(before: testCase.before, after: testCase.after, elementToken: "element")
        let output = CasingPass.apply(
            testCase.text, context: context, language: testCase.language, style: testCase.style, mode: testCase.mode)
        #expect(output == testCase.expected)
    }

    @Test func atLeastFortyThreeCases() {
        #expect(Self.cases.count >= 43)
    }

    @Test func withoutContextTheTextIsUnchanged() {
        for mode in [CasingPass.Mode.full, .spacingOnly] {
            #expect(
                CasingPass.apply("The launch moved.", context: nil, language: .en, style: .standard, mode: mode)
                    == "The launch moved.")
        }
        #expect(
            CasingPass.apply("Vraiment?", context: nil, language: .fr, style: .standard, mode: .full)
                == "Vraiment\u{202F}?")
        #expect(
            CasingPass.apply("Vraiment?", context: nil, language: .fr, style: .standard, mode: .spacingOnly)
                == "Vraiment?")
    }
}
