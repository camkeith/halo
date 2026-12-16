import Foundation
import Testing

@testable import Halo

@Suite struct VaultGenerationManifestTests {
    @Test func aChangedFileIsNotRetired() {
        let gone = Data("old\n".utf8)
        let stay = Data("stay\n".utf8)
        let previous = VaultGenerationManifest(entries: [
            VaultManifestEntry.make(path: "Gone.md", bytes: gone),
            VaultManifestEntry.make(path: "Today.md", bytes: stay),
        ])
        let next = VaultGenerationManifest(entries: [VaultManifestEntry.make(path: "Today.md", bytes: stay)])
        let intact = VaultGenerationManifest.retirement(previous: previous, next: next) { path in
            path == "Gone.md" ? gone : stay
        }
        #expect(intact.retire == ["Gone.md"])
        #expect(intact.conflicts.isEmpty)
        let edited = VaultGenerationManifest.retirement(previous: previous, next: next) { path in
            path == "Gone.md" ? Data("edited\n".utf8) : stay
        }
        #expect(edited.retire.isEmpty)
        #expect(edited.conflicts == ["Gone.md"])
    }

    @Test func theManifestRoundTripsAndRejectsAHostilePath() throws {
        let manifest = VaultGenerationManifest(entries: [
            VaultManifestEntry.make(path: "Work/Today.md", bytes: Data("hello\n".utf8))
        ])
        let decoded = try VaultGenerationManifest.decode(manifest.encode())
        #expect(decoded == manifest)
        var hostile = Data("halo-manifest 1\n../Secret.md\tnote\t0\t".utf8)
        hostile.append(Data(repeating: UInt8(ascii: "a"), count: 64))
        hostile.append(Data("\n".utf8))
        #expect(throws: VaultPathError.self) { try VaultGenerationManifest.decode(hostile) }
    }
}
