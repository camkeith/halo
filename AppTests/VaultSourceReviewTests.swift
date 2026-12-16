import CryptoKit
import Darwin
import Foundation
import Testing

@testable import Halo

@Suite struct VaultSourceReviewTests {
    @Test func reviewBindsOnlyAcceptedPayloads() throws {
        try fixture { base in
            let note = Data("See ![[Shot.png]].\n".utf8)
            let png = Data([0x89, 0x50, 0x4E, 0x47])
            let opaque = Data([0x00, 0xFF])
            try note.write(to: base.appending(path: "Note.md"))
            try png.write(to: base.appending(path: "Shot.png"))
            try png.write(to: base.appending(path: "Unused.png"))
            try opaque.write(to: base.appending(path: "Board.canvas"))

            let root = try VaultRoot(picked: base, protecting: [])
            let review = try VaultSourceReview.prepare(in: root, taken: [], byteBudget: note.count + 6)
            #expect(review.preparation.notes.map(\.path) == ["Note.md"])
            #expect(review.preparation.attachments.map(\.path) == ["Shot.png"])
            #expect(review.preparation.opaque == ["Board.canvas"])
            #expect(review.preparation.skipped == ["Unused.png"])
            #expect(
                review.digests == [
                    "Note.md": Data(SHA256.hash(data: note)),
                    "Shot.png": Data(SHA256.hash(data: png)),
                    "Board.canvas": Data(SHA256.hash(data: opaque)),
                ])
            #expect(try review.revalidate() == ["Note.md": note, "Shot.png": png, "Board.canvas": opaque])
        }
    }

    @Test func revalidationRejectsSameSizeEditsAndNewFiles() throws {
        try fixture { base in
            let note = base.appending(path: "Note.md")
            let original = Data("one".utf8)
            try original.write(to: note)
            let root = try VaultRoot(picked: base, protecting: [])
            let review = try VaultSourceReview.prepare(in: root, taken: [], byteBudget: 16)

            try Data("two".utf8).write(to: note)
            #expect(throws: VaultSourceReview.RevalidationError.sourceChanged) { try review.revalidate() }

            try original.write(to: note)
            let accepted = try review.revalidate()
            try original.write(to: base.appending(path: "Other.md"))
            #expect(throws: VaultSourceReview.RevalidationError.sourceChanged) { try review.revalidate() }
            #expect(accepted == ["Note.md": original])
        }
    }

    @Test func revalidationKeepsThePickedDirectory() throws {
        try fixture { base in
            let picked = base.appending(path: "Picked", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
            let original = Data("one".utf8)
            try original.write(to: picked.appending(path: "Note.md"))
            let review = try VaultSourceReview.prepare(
                in: VaultRoot(picked: picked, protecting: []), taken: [], byteBudget: 16)

            try FileManager.default.moveItem(at: picked, to: base.appending(path: "Moved"))
            try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
            try Data("two".utf8).write(to: picked.appending(path: "Note.md"))
            #expect(try review.revalidate() == ["Note.md": original])
        }
    }

    @Test func reviewReportsAFileThatExceedsTheReadBudget() throws {
        try fixture { base in
            try Data("too large".utf8).write(to: base.appending(path: "Large.md"))
            try Data("ok".utf8).write(to: base.appending(path: "Small.md"))
            let root = try VaultRoot(picked: base, protecting: [])
            let review = try VaultSourceReview.prepare(in: root, taken: [], byteBudget: 4)
            #expect(review.preparation.notes.map(\.path) == ["Small.md"])
            #expect(review.preparation.oversized == ["Large.md"])
            #expect(review.preparation.unreadable.isEmpty)
            #expect(Set(review.digests.keys) == ["Small.md"])
        }
    }

    private func fixture(_ run: (URL) throws -> Void) throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(resolved) }
        let base = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        try run(base)
    }
}
