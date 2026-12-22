import Foundation
import HaloData

/// THE SEAM TO REDO when the heard store (`LocalStore+Heard`, tasks 2.1 to 2.7) merges: `LocalStore` as the library
/// Always-on writes to.
///
/// This build has no heard store and `AlwaysOnOffer.missing` holds `.store`, so no code path reaches these methods.
/// They refuse rather than pretend. With the merge, in one change: delete the first group, whose signatures are the
/// store's own (left here, they would hide the store's), give the second group its bodies from design.md D19, and
/// remove `.store`.
extension LocalStore: AlwaysOnLibrary {
    private nonisolated static var unbuilt: StoreError { .notOpen }

    // MARK: Delete: the heard store has these

    func createHeard(id: UUID, startedAt: Date, language: String?, textExpiresAt: Date?) async throws -> String {
        throw Self.unbuilt
    }

    func addHeardDictation(id: String, samples: Range<Int>) async throws { throw Self.unbuilt }

    func finishHeard(id: String, endedAt: Date) async throws { throw Self.unbuilt }

    func zeroHeard(id: String, samples: Range<Int>) async throws { throw Self.unbuilt }

    func discardHeard(id: String) async throws -> Bool { throw Self.unbuilt }

    func heardCount(textBefore: Date?, audioBefore: Date?) async throws -> Int { throw Self.unbuilt }

    func heardBytes() async throws -> Int { throw Self.unbuilt }

    func trashAllHeard(at time: Date) async throws -> [String] { throw Self.unbuilt }

    func deleteAllHeardNow() async throws -> Int { throw Self.unbuilt }

    // MARK: Map: these need a body

    func beginHeardPiece(id: String, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date) async throws {
        throw Self.unbuilt
    }

    func appendHeardAudio(id: String, samples: [Float]) async throws { throw Self.unbuilt }

    func finishHeardPiece(id: String) async throws { throw Self.unbuilt }

    func applyHeardWindows(textSeconds: TimeInterval?, audioSeconds: TimeInterval, at instant: Date) async throws {
        throw Self.unbuilt
    }

    func waitingHeard() async throws -> [AlwaysOnWaitingConversation] { throw Self.unbuilt }
}
