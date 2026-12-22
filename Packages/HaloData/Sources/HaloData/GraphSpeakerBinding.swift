import Foundation
import GRDB
import HaloCore

/// One speaker of a meeting as the owner saw it when they said who it is. It names a row, never a voice: Halo keeps no
/// profile and no measurement of anyone's voice (add-knowledge-graph D5, O8).
public struct MeetingSpeakerLabel: Equatable, Sendable, Identifiable {
    public let id: String
    public let meetingID: String
    public let typedName: String?
    /// The linked person's `entity.id`.
    let person: String?
    let isOwner: Bool

    static func read(_ db: Database, id: String) throws -> Self? {
        try Row.fetchOne(
            db,
            sql: """
                SELECT s.id,s.meeting_id,s.name,s.person_id,s.is_owner FROM meeting_speaker s
                JOIN meeting m ON m.id=s.meeting_id WHERE s.id=? AND m.trashed_at IS NULL
                """, arguments: [id]
        ).map {
            Self(
                id: $0["id"], meetingID: $0["meeting_id"], typedName: $0["name"], person: $0["person_id"],
                isOwner: $0["is_owner"])
        }
    }
}

extension LocalStore {
    /// Nil for a speaker that is gone or whose meeting is in Trash.
    public func meetingSpeakerLabel(id: String) async throws -> MeetingSpeakerLabel? {
        try await read { db in try MeetingSpeakerLabel.read(db, id: id) }
    }

    /// Links a speaker to a confirmed person, as one edit with Undo. Both are compared with what the caller saw. A
    /// speaker someone else was linked to, the owner's own, or one that changed is refused, and so is a person who was
    /// renamed, merged or moved to Trash. A name typed for the speaker gives way to the person, and Undo returns it.
    public func bindIdentity(_ label: MeetingSpeakerLabel, to person: GraphOwnerIdentity, at time: Date) async throws
        -> String
    {
        try await exclusive {
            try await self.write { db in
                guard person.kind == .person, !label.isOwner, label.person == nil,
                    try MeetingSpeakerLabel.read(db, id: label.id) == label,
                    try GraphIdentityJournal.visibleOwner(db, nodeKey: person.id, asOf: nil) == person,
                    let set = try MeetingSpeakerJournal.link(
                        db, meeting: label.meetingID, speaker: label.id,
                        person: String(person.id.dropFirst("entity:".count)), createdAt: StoreTime.string(from: time))
                else { throw StoreError.conflict }
                return set
            }
        }
    }
}
