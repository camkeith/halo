#if DEBUG
    import AppKit
    import HaloCore

    /// `-HaloCalendarWriteProbe <absolute output file>` (add-calendar-editing 1.1, check P1): a person's check of what
    /// EventKit does on a throwaway calendar, before Halo is trusted with real events. It starts nothing else, removes
    /// what it made and reports codes, counts and field names only.
    enum CalendarWriteProbe {
        static let argument = "-HaloCalendarWriteProbe"
        nonisolated static let title = "Halo probe"

        static func outputFile(in arguments: [String]) -> URL? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1),
                arguments[index + 1].hasPrefix("/")
            else { return nil }
            return URL(filePath: arguments[index + 1])
        }

        static func runIfRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard arguments.contains(argument) else { return false }
            guard let file = outputFile(in: arguments) else {
                NSApp.terminate(nil)
                return true
            }
            Task {
                let report = await run()
                if let data = try? JSONSerialization.data(
                    withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                {
                    try? data.write(to: file, options: .atomic)
                }
                NSApp.terminate(nil)
            }
            return true
        }

        @concurrent private nonisolated static func run() async -> [String: String] {
            let backend = EventKitBackend()
            if backend.authorizationStatus() != .fullAccess { _ = try? await backend.requestFullAccess() }
            guard backend.authorizationStatus() == .fullAccess else { return ["refused": "noFullAccess"] }
            let calendars = backend.probeCalendarIDs()
            guard calendars.count == 1 else {
                return ["refused": "writableCalendarsNamedHaloSyncTest=\(calendars.count)"]
            }
            var report = backend.writeProbe(in: calendars[0])
            let store = CalendarStore(backend: backend)
            report.merge(await storeReport(store, calendarID: calendars[0])) { first, _ in first }
            report.merge(await splitReport(store, calendarID: calendars[0])) { first, _ in first }
            report["cleanup.eventsLeft"] = "\(backend.removeProbeEvents(from: calendars[0]))"
            return report
        }

        /// (h) The writer's own calls on `store`, one kind of event at a time: add, change, undo the change, delete,
        /// and make it again. After each the event is read as the grid reads it. A field named here comes back from
        /// EventKit unlike it was saved, so the compare before an Undo would refuse with "changed in another app"
        /// (D7). An error names the step that failed.
        nonisolated static func storeReport(_ store: CalendarStore, calendarID: String, now: Date = Date()) async
            -> [String: String]
        {
            var report: [String: String] = [:]
            for (name, draft) in drafts(calendarID: calendarID, now: now) {
                let span: CalendarSpan = draft.recurrence == nil ? .this : .future
                var step = "create"
                do {
                    let made = try await found(store.create(draft))
                    step = "read"
                    let saved = try await read(made, in: store)
                    report["h.\(name).readsBackDifferently"] = differing(draft, saved)
                    if case .rule(let rule)? = draft.recurrence, case .date? = rule.end {
                        report["h.\(name).occurrences"] = "\(try await series(of: made, in: store)) of 3"
                    }

                    var moved = saved
                    moved.title = "\(title) changed"
                    moved.start = Calendar.current.date(byAdding: .day, value: 1, to: saved.start) ?? saved.start
                    moved.end = Calendar.current.date(byAdding: .day, value: 1, to: saved.end) ?? saved.end
                    if saved.alerts.count > 1 { moved.alerts = [.relative(-300)] + saved.alerts.dropFirst() }
                    let change = CalendarEventChange(from: saved, to: moved)
                    step = "change"
                    let changed = try await found(store.write(change, to: made, span: span))
                    step = "readChange"
                    report["h.\(name).changeReadsBackDifferently"] =
                        differing(moved, try await read(changed, in: store))
                    step = "undoChange"
                    let undone = try await found(store.write(change.inverse, to: changed, span: span))
                    step = "readUndo"
                    report["h.\(name).undoLeavesDifferent"] = differing(saved, try await read(undone, in: store))

                    step = "delete"
                    let expected = CalendarEventDraft(occurrence: undone)
                    let removal = try await store.remove(undone, expected: expected, span: span)
                    report["h.\(name).leftAfterDelete"] = "\(try await series(of: undone, in: store))"
                    step = "makeAgain"
                    guard let removed = removal.removed else { throw CalendarWriteError.gone }
                    let again = try await found(store.create(removed))
                    step = "readAgain"
                    report["h.\(name).madeAgainReadsBackDifferently"] =
                        differing(saved, try await read(again, in: store))
                    step = "deleteAgain"
                    _ = try await store.remove(again, expected: CalendarEventDraft(occurrence: again), span: span)
                } catch {
                    report["h.\(name).error"] = "\(step):\((error as? CalendarWriteError)?.reason.rawValue ?? "read")"
                }
            }
            return report
        }

        /// (i) "All Future Events" from the second of four days: the later part is found and changed again under the key
        /// the write gave back, and the first day, whose repeat now ends sooner, can still be deleted.
        nonisolated static func splitReport(_ store: CalendarStore, calendarID: String, now: Date = Date()) async
            -> [String: String]
        {
            var report: [String: String] = [:]
            var step = "create"
            do {
                guard var draft = drafts(calendarID: calendarID, now: now).first?.1 else { return [:] }
                let days = { (count: Int, date: Date) in
                    Calendar.current.date(byAdding: .day, value: count, to: date) ?? date
                }
                (draft.start, draft.end) = (days(35, draft.start), days(35, draft.end))
                draft.recurrence = CalendarRepeatChoice.daily.recurrence(end: .afterCount(4))
                let first = try await found(store.create(draft))
                step = "findSecond"
                let shown = try await store.fetch(around(first, days: 7), hidden: [], depth: .full).occurrences
                    .filter { $0.key.itemID == first.key.itemID }
                    .sorted { $0.start < $1.start }
                report["i.occurrences"] = "\(shown.count) of 4"
                guard shown.count > 1 else { throw CalendarWriteError.gone }
                let saved = try await read(shown[1], in: store)
                var moved = saved
                (moved.start, moved.end) = (saved.start.addingTimeInterval(3600), saved.end.addingTimeInterval(3600))
                step = "moveLater"
                let later = try await found(
                    store.write(CalendarEventChange(from: saved, to: moved), to: shown[1], span: .future))
                step = "readLater"
                // The write gave back the later part's own repeat.
                moved.recurrence = later.recurrence
                let readBack = try await read(later, in: store)
                report["i.laterReadsBackDifferently"] = differing(moved, readBack)
                report["i.laterIsANewItem"] = "\(later.key.itemID != first.key.itemID)"
                var changed = readBack
                changed.title = "\(title) changed"
                step = "changeLater"
                let again = try await found(
                    store.write(CalendarEventChange(from: readBack, to: changed), to: later, span: .future))
                step = "deleteLater"
                _ = try await store.remove(again, expected: CalendarEventDraft(occurrence: again), span: .future)
                report["i.leftOfLater"] = "\(try await series(of: again, in: store))"
                step = "deleteFirst"
                _ = try await store.remove(first, expected: CalendarEventDraft(occurrence: first), span: .future)
                report["i.leftAfterDelete"] = "\(try await series(of: first, in: store))"
            } catch {
                report["i.error"] = "\(step):\((error as? CalendarWriteError)?.reason.rawValue ?? "read")"
            }
            return report
        }

        /// One draft of each kind the editor makes, with dates as they are stored.
        private nonisolated static func drafts(calendarID: String, now: Date) -> [(String, CalendarEventDraft)] {
            let calendar = Calendar.current
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            func day(_ offset: Int, _ hour: Int = 0) -> Date {
                let date = calendar.date(byAdding: .day, value: offset, to: tomorrow) ?? tomorrow
                return calendar.date(byAdding: .hour, value: hour, to: date) ?? date
            }
            func draft(
                _ start: Date, _ end: Date, allDay: Bool = false, zone: TimeZone? = .current,
                repeats: CalendarRecurrence? = nil
            ) -> CalendarEventDraft {
                CalendarEventDraft(
                    title: title, calendarID: calendarID, start: start, end: end, isAllDay: allDay,
                    timeZone: allDay ? nil : zone, location: title, url: URL(string: "https://example.com/halo"),
                    notes: title, alerts: [.relative(allDay ? -54_000 : -900)], recurrence: repeats)
            }
            /// Every day until the third one, as the editor stores End Repeat, On Date.
            func untilDay(_ offset: Int) -> CalendarRecurrence? {
                CalendarRepeatChoice.daily.recurrence(
                    end: .onDate(CalendarWriteTimes.lastMoment(of: day(offset), in: calendar)))
            }
            var twoAlerts = draft(day(43, 9), day(43, 10))
            twoAlerts.alerts = [.relative(-900), .relative(-3600)]
            let monday =
                calendar.nextDate(after: day(68), matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)
                ?? day(68)
            let nine = calendar.date(byAdding: .hour, value: 9, to: monday) ?? monday
            return [
                ("timed", draft(day(40, 9), day(40, 10))),
                ("floating", draft(day(41, 9), day(41, 10), zone: nil)),
                ("twoAlerts", twoAlerts),
                ("allDay", draft(day(45), day(46), allDay: true)),
                ("twoDays", draft(day(48), day(50), allDay: true)),
                ("dailyUntil", draft(day(52, 9), day(52, 10), repeats: untilDay(54))),
                ("allDayUntil", draft(day(56), day(57), allDay: true, repeats: untilDay(58))),
                (
                    "weekly",
                    draft(day(65, 9), day(65, 10), repeats: CalendarRepeatChoice.weekly.recurrence(end: .afterCount(3)))
                ),
                (
                    "weekdays",
                    draft(
                        nine, nine.addingTimeInterval(3600),
                        repeats: CalendarRepeatChoice.weekdays.recurrence(end: .afterCount(3)))
                ),
            ]
        }

        private nonisolated static func found(_ result: CalendarWriteResult) throws -> CalendarOccurrence {
            guard let occurrence = result.occurrence else { throw CalendarWriteError.gone }
            return occurrence
        }

        private nonisolated static func around(_ occurrence: CalendarOccurrence, days: Double = 2) -> DateInterval {
            DateInterval(
                start: occurrence.start.addingTimeInterval(-2 * 86_400),
                end: occurrence.end.addingTimeInterval(days * 86_400))
        }

        /// The event as the grid and the editor read it.
        private nonisolated static func read(_ occurrence: CalendarOccurrence, in store: CalendarStore) async throws
            -> CalendarEventDraft
        {
            let fetch = try await store.fetch(around(occurrence), hidden: [], depth: .full)
            guard let shown = fetch.occurrences.first(where: { $0.key == occurrence.key }) else {
                throw CalendarWriteError.gone
            }
            guard let detail = try await store.detail(for: shown) else { throw CalendarWriteError.gone }
            return CalendarEventDraft(occurrence: shown, detail: detail)
        }

        /// How many occurrences of the event are in the week after it starts.
        private nonisolated static func series(of occurrence: CalendarOccurrence, in store: CalendarStore) async throws
            -> Int
        {
            try await store.fetch(around(occurrence, days: 7), hidden: [], depth: .full).occurrences.count {
                $0.key.itemID == occurrence.key.itemID
            }
        }

        /// Field names only, never a value.
        private nonisolated static func differing(_ from: CalendarEventDraft, _ to: CalendarEventDraft) -> String {
            let fields = CalendarEventChange(from: from, to: to).changedFields.map(\.rawValue).sorted()
            return fields.isEmpty ? "none" : fields.joined(separator: ",")
        }
    }
#endif
