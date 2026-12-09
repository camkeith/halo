import Testing

@testable import HaloData

struct GraphResolverTests {
    @Test func foldsNamesWithoutFoldingLookalikeScriptsOrKinds() {
        let people = [person("1", "José da Silva"), person("2", "Jоsé da Silva")]
        #expect(resolve("  JOSE\u{301}\tda  silva ", people) == .linked("1"))
        #expect(resolve("Jоsé da Silva", people) == .linked("2"))
        #expect(resolve("J\u{043E}sé da Silva", [people[0]]) == .unresolved([]))
        let organization = GraphResolver.Candidate(id: "3", kind: .organization, name: "José da Silva")
        #expect(resolve("Jose da Silva", people + [organization]) == .linked("1"))
    }

    @Test func preservesSameNameAndAttendeeTies() {
        let address = GraphResolver.Address(value: "ari@example.org", scope: "meeting", confirmed: false)
        let people = [
            person("b", "Ari Lane"), person("a", "Ari Lane", addresses: [address]), person("c", "Ari Vale"),
        ]
        #expect(resolve("Ari Lane", people) == .unresolved(["a", "b"]))
        #expect(resolve("Ari", people, form: .firstName, attendees: ["a", "c"]) == .unresolved(["a", "c"]))
        #expect(resolve("Ari", people, form: .firstName, attendees: ["b"]) == .linked("b"))
        #expect(resolve("Ari", people, form: .firstName) == .unresolved([]))
        #expect(
            resolve("Ari", people, form: .firstName, scope: "meeting", address: address.value, attendees: ["a", "b"])
                == .unresolved(["a", "b"]))
    }

    @Test func requiresAliasConfirmationAndMatchingScope() {
        let aliases = [
            GraphResolver.Alias(name: "Ren Vale", scope: "vault-a", confirmed: true),
            GraphResolver.Alias(name: "Rae Vale", scope: nil, confirmed: false),
        ]
        let people = [person("1", "Iris Shore", aliases: aliases)]
        #expect(resolve("Ren Vale", people, scope: "vault-a") == .linked("1"))
        #expect(resolve("Ren Vale", people, scope: "vault-b") == .unresolved([]))
        #expect(resolve("Rae Vale", people) == .unresolved([]))
    }

    @Test func firstNameAliasesRequireConfirmedScopeAndAnAttendee() {
        let scoped = GraphResolver.Alias(name: "RéN", scope: "meeting-a", confirmed: true)
        let unconfirmed = GraphResolver.Alias(name: "Ren", scope: "meeting-a", confirmed: false)
        let full = GraphResolver.Alias(name: "Ren Pike", scope: "meeting-a", confirmed: true)
        let people = [
            person("z", "Iris Shore", aliases: [scoped]),
            person("a", "Ren Vale"),
            person("b", "Iris Ross", aliases: [unconfirmed]),
            person("c", "Iris Pike", aliases: [full]),
        ]
        #expect(
            resolve("REN", people, form: .firstName, scope: "meeting-a", attendees: ["z", "b", "c"]) == .linked("z"))
        #expect(
            resolve("Ren", people, form: .firstName, scope: "meeting-a", attendees: ["z", "a"])
                == .unresolved(["a", "z"]))
        #expect(resolve("Ren", people, form: .firstName, scope: "meeting-b", attendees: ["z"]) == .unresolved([]))
        #expect(resolve("Ren", people, form: .firstName, scope: "meeting-a") == .unresolved([]))
    }

    @Test func honorsEvidenceBackedKeysBeforeNamesWithoutCrossingScopes() {
        let key = GraphResolver.SourceKey(scope: "calendar-a", value: "opaque")
        let people = [person("1", "Ari Lane"), person("2", "Ari Vale", keys: [key])]
        #expect(resolve("Ari Lane", people, scope: "calendar-a", key: key) == .linked("2"))
        #expect(resolve("Ari Lane", people, scope: "calendar-b", key: key) == .linked("1"))
        #expect(resolve("Ari Vale", people, authoredID: "1") == .linked("1"))
        #expect(resolve("Ari Vale", people, authoredID: "missing") == .unresolved([]))
    }

    @Test func firstNameFallbackIsDisabledByDefault() {
        let people = [person("attendee", "Iris Shore"), contact("contact", alias: "Ren")]
        let evidence = GraphResolver.ContactsFallback(
            seededPersonIDs: ["contact"], priorEligibleCoOccurrences: ["contact": ["attendee"]])
        #expect(resolve("Ren", people, form: .firstName, attendees: ["attendee"]) == .unresolved([]))
        #expect(
            resolve("Ren", people, form: .firstName, attendees: ["attendee"], contactsFallback: evidence)
                == .unresolved([]))
    }

    @Test func firstNameFallbackLinksOneEligiblePerson() {
        let people = [person("attendee", "Iris Shore"), contact("contact", alias: "RéN", scope: "episode")]
        let evidence = GraphResolver.ContactsFallback(
            enabled: true, seededPersonIDs: ["contact"], priorEligibleCoOccurrences: ["contact": ["attendee"]])
        #expect(
            resolve(
                "Ren", people, form: .firstName, scope: "episode", attendees: ["attendee"], contactsFallback: evidence)
                == .linked("contact"))
    }

    @Test(arguments: [
        "unseeded", "unconfirmed", "other scope", "other attendee", "no history", "distinct", "other kind", "no alias",
        "near alias",
    ])
    func firstNameFallbackRequiresEveryEligibilityCondition(_ missing: String) {
        let candidate = contact(
            "contact", alias: missing == "no alias" ? nil : (missing == "near alias" ? "Renn" : "Ren"),
            scope: missing == "other scope" ? "other" : "episode", confirmed: missing != "unconfirmed",
            kind: missing == "other kind" ? .organization : .person)
        let evidence = GraphResolver.ContactsFallback(
            enabled: true,
            seededPersonIDs: missing == "unseeded" ? [] : ["contact"],
            priorEligibleCoOccurrences: missing == "no history"
                ? [:]
                : [
                    "contact": [missing == "other attendee" ? "absent" : "attendee"]
                ])
        let distinct: Set<GraphResolver.DistinctPair> = missing == "distinct" ? [.init("known", "contact")] : []
        #expect(
            resolve(
                "Ren", [person("attendee", "Iris Shore"), candidate], form: .firstName, scope: "episode",
                attendees: ["attendee"], knownID: "known", distinct: distinct, contactsFallback: evidence)
                == .unresolved([]))
    }

    @Test func firstNameFallbackPreservesMultipleEligiblePeople() {
        let people = [person("attendee", "Iris Shore"), contact("z", alias: "Ren"), contact("a", alias: "Ren")]
        let evidence = GraphResolver.ContactsFallback(
            enabled: true, seededPersonIDs: ["a", "z"],
            priorEligibleCoOccurrences: ["a": ["attendee"], "z": ["attendee"]])
        #expect(
            resolve("Ren", people, form: .firstName, attendees: ["attendee"], contactsFallback: evidence)
                == .unresolved(["a", "z"]))
    }

    @Test func firstNameFallbackDoesNotOverrideAttendeeEvidence() {
        let people = [person("a", "Ren Shore"), person("b", "Ren Hale"), contact("contact", alias: "Ren")]
        let evidence = GraphResolver.ContactsFallback(
            enabled: true, seededPersonIDs: ["contact"], priorEligibleCoOccurrences: ["contact": ["a", "b"]])
        #expect(resolve("Ren", people, form: .firstName, attendees: ["a"], contactsFallback: evidence) == .linked("a"))
        #expect(
            resolve("Ren", people, form: .firstName, attendees: ["a", "b"], contactsFallback: evidence)
                == .unresolved(["a", "b"]))
        #expect(
            resolve(
                "Ren", people, form: .firstName, attendees: ["a"], knownID: "known", distinct: [.init("known", "a")],
                contactsFallback: evidence) == .unresolved(["a"]))
    }

    @Test func unconfirmedAddressesNeedScopedNameCorroboration() {
        let address = GraphResolver.Address(value: "ari+invite@Example.org", scope: "calendar-a", confirmed: false)
        let people = [person("1", "Ari Lane", addresses: [address]), person("2", "Ari Lane")]
        #expect(resolve("Ari Lane", people, scope: "calendar-a", address: "ari+invite@example.org") == .linked("1"))
        #expect(resolve("", people, scope: "calendar-a", address: "ari+invite@example.org") == .unresolved([]))
        #expect(
            resolve("Ari Lane", people, scope: "calendar-b", address: "ari+invite@example.org")
                == .unresolved(["1", "2"]))
        #expect(
            resolve("Ari Lane", people, scope: "calendar-a", address: "ari@example.org") == .unresolved(["1", "2"]))
        #expect(
            resolve("Ari Lane", people, scope: "calendar-a", address: "Ari+invite@example.org")
                == .unresolved(["1", "2"]))
        #expect(
            resolve("Ari Lane", people, scope: "calendar-a", address: "ari+invite@ex\u{0430}mple.org")
                == .unresolved(["1", "2"]))
        #expect(
            resolve("Ari Lane", people, form: .asr, scope: "calendar-a", address: address.value)
                == .unresolved(["1", "2"]))
        #expect(!address.confirmed)
    }

    @Test func confirmedAddressesDoNotOverrideConflictingIdentities() {
        let address = GraphResolver.Address(value: "a.ri@example.org", scope: nil, confirmed: true)
        let people = [person("1", "Ari Lane", addresses: [address]), person("2", "Ari Vale")]
        #expect(resolve("", people, address: "a.ri@EXAMPLE.ORG") == .linked("1"))
        #expect(resolve("", people, address: "ari@example.org") == .unresolved([]))
        #expect(resolve("Ari Vale", people, address: "a.ri@example.org") == .unresolved(["1", "2"]))
        #expect(
            resolve("", people + [person("3", "Ari Pike", addresses: [address])], address: "a.ri@example.org")
                == .unresolved(["1", "3"]))
    }

    @Test func neverLinksAnExplicitlyDistinctIdentity() {
        let people = [person("1", "Iris Shore"), person("2", "Ari Lane")]
        let pair = GraphResolver.DistinctPair("2", "1")
        #expect(resolve("Ari Lane", people, knownID: "1", distinct: [pair]) == .unresolved(["2"]))
        #expect(resolve("Ari Lane", people, authoredID: "2", knownID: "1", distinct: [pair]) == .unresolved(["2"]))
        #expect(resolve("Ari Lane", people, distinct: [pair]) == .linked("2"))
    }

    @Test func exactASRSpellingDoesNotHidePlausibleDistinctIdentities() {
        let unconfirmed = GraphResolver.Address(value: "steven@example.org", scope: "meeting", confirmed: false)
        let key = GraphResolver.SourceKey(scope: "meeting", value: "speaker-1")
        let people = [
            person("z", "Steven Clarke", keys: [key], addresses: [unconfirmed]),
            person("a", "Stephen Clarke"),
        ]
        let distinct: Set<GraphResolver.DistinctPair> = [.init("a", "z")]
        #expect(resolve("Steven Clarke", people, distinct: distinct) == .linked("z"))
        #expect(resolve("Steven Clarke", [people[0]], form: .asr) == .linked("z"))
        #expect(resolve("Steven Clarke", people, form: .asr, distinct: distinct) == .unresolved(["a", "z"]))
        #expect(
            resolve("Steven Clarke", people, form: .asr, scope: "meeting", address: unconfirmed.value)
                == .unresolved(["a", "z"]))
        #expect(resolve("Steven Clarke", people, form: .asr, scope: "meeting", key: key) == .linked("z"))

        let confirmed = GraphResolver.Address(value: unconfirmed.value, scope: "meeting", confirmed: true)
        let corroborated = [person("z", "Steven Clarke", addresses: [confirmed]), people[1]]
        #expect(
            resolve("Steven Clarke", corroborated, form: .asr, scope: "meeting", address: confirmed.value)
                == .linked("z"))

        let many = (10..<50).map { person(String($0), "Stephen Clarke") }
        let review = (10..<18).map(String.init) + ["z"]
        #expect(resolve("Steven Clarke", many + people, form: .asr) == .unresolved(review))
        #expect(resolve("Steven Clarke", (many + people).reversed(), form: .asr) == .unresolved(review))
    }

    @Test func fuzzyASRMatchesStayUnresolvedWithDeterministicBoundedCandidates() {
        let people = [person("b", "Steven Clarke"), person("a", "Stefan Clarke"), person("c", "Morgan Wells")]
        #expect(resolve("Dr. Stephen Clarke", people) == .unresolved([]))
        #expect(resolve("Dr. Stephen Clarke", people, form: .asr) == .unresolved(["a", "b"]))
        #expect(resolve("Morgn Wells", people, form: .asr) == .unresolved(["c"]))
        let many = (10..<50).map { person(String($0), "Steven Clarke") }
        #expect(resolve("Stephen Clarke", many.reversed(), form: .asr) == .unresolved((10..<18).map(String.init)))
    }

    private func person(
        _ id: String, _ name: String, keys: [GraphResolver.SourceKey] = [],
        aliases: [GraphResolver.Alias] = [], addresses: [GraphResolver.Address] = []
    ) -> GraphResolver.Candidate {
        .init(id: id, kind: .person, name: name, keys: keys, aliases: aliases, addresses: addresses)
    }

    private func contact(
        _ id: String, alias: String?, scope: String? = nil, confirmed: Bool = true, kind: GraphResolver.Kind = .person
    ) -> GraphResolver.Candidate {
        .init(
            id: id, kind: kind, name: "Ren Vale",
            aliases: alias.map { [.init(name: $0, scope: scope, confirmed: confirmed)] } ?? [])
    }

    private func resolve(
        _ name: String, _ candidates: [GraphResolver.Candidate], form: GraphResolver.Form = .fullName,
        scope: String? = nil, address: String? = nil, key: GraphResolver.SourceKey? = nil,
        authoredID: String? = nil, attendees: Set<String> = [], knownID: String? = nil,
        distinct: Set<GraphResolver.DistinctPair> = [], contactsFallback: GraphResolver.ContactsFallback? = nil
    ) -> GraphResolver.Result {
        GraphResolver.resolve(
            .init(
                kind: .person, name: name, form: form, scope: scope, address: address,
                key: key, authoredID: authoredID, attendeeIDs: attendees, knownID: knownID),
            candidates: candidates, distinct: distinct, contactsFallback: contactsFallback)
    }
}
