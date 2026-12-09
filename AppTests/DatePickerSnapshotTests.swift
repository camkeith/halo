#if DEBUG
    import AppKit
    import Testing
    @testable import Halo

    @MainActor
    struct DatePickerSnapshotTests {
        @Test func galleryAndSinglePickerModesAreRegistered() throws {
            let names = [
                "date-picker-fields", "date-picker-date", "date-picker-date-time",
                "date-picker-date-time-24h", "date-picker-date-time-remove", "date-picker-empty-optional",
            ]
            for name in names {
                try checkRegistration(name)
            }
        }

        @Test(arguments: [
            "date-picker-typed", "date-picker-typed-pending", "date-picker-typed-unreadable",
            "date-picker-typed-rolled", "date-picker-typed-time-only", "date-picker-time-zone",
            "date-picker-time-error",
        ])
        func typedAndTimePickerFixturesAreRegistered(_ name: String) throws {
            try checkRegistration(name)
        }

        private func checkRegistration(_ name: String) throws {
            let entries = WindowSnapshot.windows.filter { $0.name == name }
            try #require(entries.count == 1, "Expected one snapshot registration for \(name)")
            let window = entries[0].make()
            defer { window.close() }
            #expect(window.title == "Date Picker")
            #expect(window.styleMask.contains(.titled))
            #expect(window.contentView != nil)
            #expect(!window.isVisible)
        }
    }
#endif
