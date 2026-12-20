import Foundation
import Testing

@testable import Halo

/// add-calendar-views D37, task 14.4: the snapshot registry's names are unique and its size is the figure
/// CLAUDE.md section 8 and docs/building.md state (the `rg -c` count it replaces missed multi-line entries).
@MainActor @Suite struct WindowSnapshotRegistryTests {
    private static var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func statedCount(in file: String) throws -> (entries: Int, pngs: Int) {
        let text = try String(contentsOf: repository.appending(path: file), encoding: .utf8)
        let match = try #require(text.firstMatch(of: /registry specifies (\d+) entries and (\d+) PNGs/))
        return (try #require(Int(match.1)), try #require(Int(match.2)))
    }

    @Test func namesAreUnique() {
        var seen: Set<String> = []
        for entry in WindowSnapshot.windows {
            #expect(!seen.contains(entry.name), "\(entry.name) is registered twice")
            seen.insert(entry.name)
        }
    }

    @Test(arguments: ["CLAUDE.md", "docs/building.md"])
    func countMatchesTheDocs(file: String) throws {
        let stated = try Self.statedCount(in: file)
        #expect(
            stated.entries == WindowSnapshot.windows.count,
            "\(file) states \(stated.entries), not \(WindowSnapshot.windows.count)")
        #expect(stated.pngs == 2 * stated.entries)
    }

    @Test func vaultStatesUseTheLibraryAndRequireTheLockedSheet() throws {
        let entries = WindowSnapshot.windows.filter { $0.name.hasPrefix("library-vault-") }
        #expect(
            Set(entries.map(\.name)) == [
                "library-vault-review", "library-vault-importing", "library-vault-interrupted",
                "library-vault-changed", "library-vault-locked", "library-vault-sources",
            ])
        let locked = try #require(entries.first { $0.name == "library-vault-locked" })
        #expect(locked.afterShow != nil && locked.opensChild)
    }

    @Test func calendarPopoverEntriesOpenARealPopover() {
        let popovers = WindowSnapshot.windows.filter { $0.name.hasPrefix("calendar-popover-") }
        #expect(!popovers.isEmpty)
        for entry in popovers { #expect(entry.afterShow != nil && entry.opensChild, "\(entry.name)") }
    }
}
