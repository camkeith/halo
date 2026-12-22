#if DEBUG
    import Foundation
    import HaloCore
    import HaloData

    /// Scores Ask's retrieval on the owner's own questions, on their own Mac (Corpus R, gate G3 of
    /// add-context-retrieval). `-HaloRetrievalEval <absolute file>` asks every kept question with words alone and, when
    /// the search model is installed, with words and meaning; it writes counts to the file and exits.
    /// `-HaloRetrievalEvalAdd YES` keeps the questions that standard input holds, one JSON object a line. Both refuse on
    /// a build machine and in a test host before anything opens the library. No question, title or passage is ever
    /// printed, logged or written outside the encrypted library.
    nonisolated enum RetrievalEvalRunner {
        enum Request: Equatable {
            case score(URL)
            case add
        }

        enum Failure: String, Error {
            /// CI, a workflow runner or a test host.
            case automated
            case relativePath
            case noQuestions
        }

        /// What the file holds: counts and rates only.
        struct Report: Codable, Equatable {
            struct Score: Codable, Equatable {
                var asked: Int
                var inFirstFive: Int
                var findAt5: Double
                var mrr: Double

                /// Gate G3 (design, Acceptance).
                var passes: Bool { findAt5 >= 0.90 && mrr >= 0.75 }

                /// Places of the first right passage, nil when none was returned.
                init(places: [Int?]) {
                    asked = places.count
                    inFirstFive = places.count { ($0 ?? .max) <= 5 }
                    findAt5 = places.isEmpty ? 0 : Double(inFirstFive) / Double(places.count)
                    mrr =
                        places.isEmpty
                        ? 0 : places.reduce(0) { $0 + ($1.map { 1 / Double($0) } ?? 0) } / Double(places.count)
                }
            }

            /// Questions whose evidence is in Trash, which are not asked.
            var waiting: Int
            var words: Score
            /// Nil without the search model.
            var hybrid: Score?
            var passesG3: Bool

            init(waiting: Int, words: Score, hybrid: Score?) {
                self.waiting = waiting
                self.words = words
                self.hybrid = hybrid
                // The gate is about the ranking that ships, so words alone can never pass it.
                passesG3 = hybrid?.passes == true
            }
        }

        struct Added: Equatable {
            var questions = 0
            /// Numbers of the lines that were refused, from 1.
            var refused: [Int] = []
        }

        private struct Line: Decodable {
            var question: String
            /// "note:Kitchen plan", "dictation:the gutter leaks" or "meeting:<id>".
            var evidence: [String]
        }

        /// Nil when neither argument is there. Launch arguments only, so a stored preference never starts it.
        static func request(arguments: [String], environment: [String: String]) throws(Failure) -> Request? {
            let score = arguments.firstIndex(of: "-HaloRetrievalEval")
            guard score != nil || arguments.contains("-HaloRetrievalEvalAdd") else { return nil }
            guard !["CI", "GITHUB_ACTIONS", "XCTestConfigurationFilePath"].contains(where: { environment[$0] != nil })
            else { throw .automated }
            guard let score else { return .add }
            guard arguments.indices.contains(score + 1), arguments[score + 1].hasPrefix("/") else {
                throw .relativePath
            }
            return .score(URL(filePath: arguments[score + 1]))
        }

        /// `openStore` runs only after the request was accepted. Returns the one line to print.
        static func run(
            arguments: [String], environment: [String: String],
            openStore: @Sendable () async throws -> LocalStore,
            embedder: @Sendable () async throws -> (any PassageEmbedder)?, input: @Sendable () -> String,
            tier: HardwareTier = .essentials, trials: RetrievalTrials = RetrievalTrials(), now: Date = .now,
            calendar: Calendar = .autoupdatingCurrent
        ) async throws -> String? {
            guard let request = try request(arguments: arguments, environment: environment) else { return nil }
            let store = try await openStore()
            switch request {
            case .add:
                let added = try await add(lines: input(), to: store, now: now, calendar: calendar)
                let refused = added.refused.map(String.init).joined(separator: ",")
                return "retrieval questions added=\(added.questions) "
                    + "refused lines=\(refused.isEmpty ? "none" : refused)"
            case .score(let file):
                let retriever = AskRetriever(store: store, tier: tier, embedder: try await embedder(), trials: trials)
                let report = try await score(retriever, now: now, calendar: calendar)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(report).write(to: file, options: .atomic)
                return logLine(report)
            }
        }

        static func logLine(_ report: Report) -> String {
            let hybrid = report.hybrid.map { "\($0.inFirstFive)" } ?? "none"
            return "retrieval eval asked=\(report.words.asked) waiting=\(report.waiting) "
                + "words=\(report.words.inFirstFive) hybrid=\(hybrid) g3=\(report.passesG3 ? 1 : 0)"
        }

        static func score(_ retriever: AskRetriever, now: Date, calendar: Calendar) async throws -> Report {
            let store = retriever.store
            let (questions, waiting) = try await store.retrievalQuestions()
            guard !questions.isEmpty else { throw Failure.noQuestions }
            let run = UUID().uuidString
            var scores: [RetrievalEvalVariant: Report.Score] = [:]
            for variant in RetrievalEvalVariant.allCases where variant == .words || retriever.embedder != nil {
                var retriever = retriever
                if variant == .words { retriever.embedder = nil }
                var places: [String: Int?] = [:]
                for question in questions {
                    let result = try await retriever.retrieve(
                        question.prompt, scope: AskScope(shipped: [.notes, .meetings, .dictations]), now: now,
                        calendar: calendar)
                    let place = result.sources.firstIndex { source in
                        SearchScope(rawValue: source.kind).map {
                            question.evidence.contains(.init(kind: $0, id: source.itemID))
                        } ?? false
                    }
                    places[question.id] = .some(place.map { $0 + 1 })
                }
                try await store.saveRetrievalResults(run: run, variant: variant, ranks: places, at: now)
                scores[variant] = Report.Score(places: Array(places.values))
            }
            return Report(
                waiting: waiting, words: scores[.words] ?? Report.Score(places: []), hybrid: scores[.hybrid])
        }

        static func add(lines: String, to store: LocalStore, now: Date, calendar: Calendar) async throws -> Added {
            var added = Added()
            for (index, text) in lines.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where !text.allSatisfy(\.isWhitespace) {
                var evidence: Set<RetrievalEvalQuestion.Evidence> = []
                let line = try? JSONDecoder().decode(Line.self, from: Data(text.utf8))
                for name in line?.evidence ?? [] {
                    guard let item = try await find(name, in: store, calendar: calendar) else { break }
                    evidence.insert(item)
                }
                if let line, evidence.count == Set(line.evidence).count,
                    (try? await store.addRetrievalQuestion(line.question, evidence: evidence, at: now)) != nil
                {
                    added.questions += 1
                } else {
                    added.refused.append(index + 1)
                }
            }
            return added
        }

        /// The one item that a name means: its id, its whole title, or words that only it holds. Nil when none or several
        /// fit, so a question is never scored against a guess.
        private static func find(
            _ name: String, in store: LocalStore, calendar: Calendar
        ) async throws -> RetrievalEvalQuestion.Evidence? {
            let parts = name.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let kind = SearchScope(rawValue: parts[0]), kind != .chat, !parts[1].isEmpty
            else { return nil }
            let rows = try await store.libraryRows(kind)
            if let row = rows.first(where: { $0.id == parts[1] }) { return .init(kind: kind, id: row.id) }
            var found = kind == .dictation ? [] : rows.filter { $0.title == parts[1] }.map(\.id)
            if found.isEmpty {
                let words = SearchQuery.askEvidence(AskQuery(terms: [.init(text: parts[1], isPhrase: true)]))
                found = try await store.searchLibrary(words, kinds: [kind], calendar: calendar, limit: 2)
                    .groups.flatMap(\.hits).map(\.id)
            }
            return found.count == 1 ? .init(kind: kind, id: found[0]) : nil
        }

        /// Replaces the normal launch when asked, and ends the process.
        @MainActor static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            let environment = ProcessInfo.processInfo.environment
            do {
                guard try request(arguments: arguments, environment: environment) != nil else { return false }
            } catch {
                fail(error)
            }
            Task {
                do {
                    let line = try await run(
                        arguments: arguments, environment: environment,
                        openStore: {
                            let store = await AppDelegate.makeLibraryStore()
                            try await store.open()
                            return store
                        },
                        embedder: { try await installedEmbedder() },
                        input: { String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) },
                        tier: HardwareModelTiers.recommend(memoryBytes: HardwareMemory.bytes ?? 0).tier,
                        trials: RetrievalTrials(defaults: .standard))
                    print(line ?? "")
                    print("retrieval eval done")
                    exit(0)
                } catch {
                    fail(error)
                }
            }
            return true
        }

        /// Nil without the search model. Loading it can take longer than Ask waits for a vector, so it is loaded first,
        /// and a model that cannot run fails the run instead of scoring words twice.
        private static func installedEmbedder() async throws -> (any PassageEmbedder)? {
            let directory = ModelStoreLocation.installDirectory(
                for: SemanticSearch.model, root: ModelStoreLocation.defaultRoot())
            guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
            let embedder = ServiceEmbedder(client: .embedded(), isAvailable: { true })
            _ = try await embedder.embed(["ready"], purpose: .query)
            return embedder
        }

        /// A code, never the text of an error, which could name a file or a query.
        private static func fail(_ error: any Error) -> Never {
            print("retrieval eval failed: \((error as? Failure)?.rawValue ?? "error")")
            exit(1)
        }
    }
#endif
