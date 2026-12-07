import Foundation
import GRDB
import HaloCore

extension LocalStore {
    /// Creates a note with one `created-note` change set. Throws `StoreError.titleTaken` when a note not in Trash
    /// holds the title under `TitleKey`. `runs` nil labels the body first-party. `folderID` files the note there
    /// (`invalidFolder` when no such folder). `dailyDate` is `YYYY-MM-DD`.
    @discardableResult
    public func createNote(
        title: String, body: String = "", runs: [TaintRun]? = nil, folderID: String? = nil,
        dailyDate: String? = nil, isTemplate: Bool = false, at time: Date
    ) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await exclusive {
            let input = self.noteIndexer?.index(title: title, body: body)
            return try await self.write { db in
                let id = try ChangeJournal.createNote(
                    db, title: title, body: body, createdAt: stamp, runs: runs, folderID: folderID,
                    dailyDate: dailyDate, isTemplate: isTemplate, indexedAt: input == nil ? nil : stamp)
                if let input { try NoteGraph.write(db, noteID: id, input: input, author: ChangeAuthor.owner.rawValue) }
                return id
            }
        }
    }

    /// The note not in Trash that holds this key (`TitleKey.make` of a title), or nil.
    public func noteID(forTitleKey key: String) async throws -> String? {
        try await exclusive {
            try await self.read { db in
                try NoteTitles.noteID(db, key: key)
            }
        }
    }

    /// "Untitled" when no note outside Trash holds it, otherwise the first free "Untitled n" from 2.
    public func nextUntitledTitle() async throws -> String {
        try await exclusive {
            try await self.read { db in
                try NoteTitles.available(db, title: NoteTitles.untitled, excluding: nil) ?? NoteTitles.untitled
            }
        }
    }
}
