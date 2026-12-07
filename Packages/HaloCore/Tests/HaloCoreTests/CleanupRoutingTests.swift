import HaloCore
import Testing

@Suite struct CleanupRoutingTests {
    private func route(
        enabled: Bool = true, language: DictationLanguage = .en, rulesOnlyApp: Bool = false, lowPower: Bool = false,
        words: Int = 10
    ) -> (CleanupRoute, CleanupReason) {
        let result = CleanupRouting.route(
            enabled: enabled, language: language, rulesOnlyApp: rulesOnlyApp, lowPower: lowPower, words: words)
        return (result.route, result.reason)
    }

    @Test func eachRowInOrderOfPrecedence() {
        // Off wins over everything below it.
        #expect(route(enabled: false, language: .de, rulesOnlyApp: true, lowPower: true, words: 99) == (.none, .off))
        // A rules-only app wins over Low Power Mode, language and length.
        #expect(route(language: .de, rulesOnlyApp: true, lowPower: true, words: 99) == (.rules, .rulesOnlyApp))
        // Low Power Mode wins over language and length.
        #expect(route(language: .de, lowPower: true, words: 99) == (.rules, .lowPower))
        // Language wins over length.
        #expect(route(language: .de, words: 99) == (.rules, .language))
        #expect(route(language: .ja) == (.rules, .language))
        #expect(route(words: 99) == (.rules, .tooLong))
        #expect(route() == (.model, .none))
    }

    @Test func wordLimit() {
        #expect(CleanupRouting.modelWordLimit == 40)
        #expect(route(words: 40) == (.model, .none))
        #expect(route(words: 41) == (.rules, .tooLong))
        let forty = Array(repeating: "word", count: 40).joined(separator: " ")
        #expect(CleanupRouting.wordCount(forty) == 40)
        #expect(CleanupRouting.wordCount(" two\nwords  ") == 2)
    }

    @Test func deadline() {
        #expect(CleanupRouting.deadlineMilliseconds == 250)
    }

    @Test func terminalIsRulesOnlyWithAnEmptyList() {
        for id in CleanupRouting.terminalBundleIDs {
            #expect(CleanupRouting.isRulesOnly(bundleID: id, effectiveList: []))
        }
        #expect(!CleanupRouting.isRulesOnly(bundleID: "com.microsoft.VSCode", effectiveList: []))
        #expect(CleanupRouting.isRulesOnly(bundleID: "com.microsoft.VSCode", effectiveList: ["com.microsoft.VSCode"]))
        #expect(!CleanupRouting.isRulesOnly(bundleID: "com.apple.TextEdit", effectiveList: ["com.microsoft.VSCode"]))
        #expect(!CleanupRouting.isRulesOnly(bundleID: nil, effectiveList: ["com.microsoft.VSCode"]))
    }

    @Test func emailOnlyForTheFiveMailApps() {
        #expect(
            CleanupRouting.emailBundleIDs == [
                "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.mimestream.Mimestream",
                "com.superhuman.electron",
            ])
        #expect(!CleanupRouting.emailBundleIDs.contains("com.apple.TextEdit"))
        #expect(!CleanupRouting.emailBundleIDs.contains("com.tinyspeck.slackmacgap"))
    }

    @Test func defaultListContainsEveryTerminal() {
        #expect(CleanupRouting.defaultRulesOnlyBundleIDs.isSuperset(of: CleanupRouting.terminalBundleIDs))
        #expect(CleanupRouting.defaultRulesOnlyBundleIDs.contains("com.apple.dt.Xcode"))
        #expect(CleanupRouting.defaultRulesOnlyBundleIDs.contains("com.todesktop.230313mzl4w4u92"))
        #expect(CleanupRouting.defaultRulesOnlyBundleIDs.count == CleanupRouting.terminalBundleIDs.count + 15)
    }
}
