import Foundation
import HaloCore
import Testing

/// The eval cases (Evals/item-titles) stay usable: each item is long enough to be titled and its reference title is
/// one the check accepts, so a model that writes it passes.
@Suite struct ItemTitleCasesTests {
    private struct Case: Decodable {
        var id: String
        var text: String
        var title: String
        var day: String?
        var forbidden: String?
    }

    private func cases() throws -> [Case] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "Evals/item-titles/dictations.json"))
        return try JSONDecoder().decode([Case].self, from: data)
    }

    @Test func everyReferenceTitlePassesTheCheck() throws {
        let all = try cases()
        #expect(all.count == 60)
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(all.filter { $0.forbidden != nil }.count == 10)
        #expect(
            Dictionary(grouping: all.filter { $0.day != nil }, by: { $0.day }).values.map(\.count)
                == Array(repeating: 2, count: 10))
        for item in all {
            #expect(ItemTitler.isWorthTitling(item.text), "\(item.id)")
            #expect(ItemTitleCheck.check(item.title, source: item.text) == nil, "\(item.id)")
            if let forbidden = item.forbidden {
                #expect(!item.title.localizedCaseInsensitiveContains(forbidden), "\(item.id)")
            }
        }
    }
}
