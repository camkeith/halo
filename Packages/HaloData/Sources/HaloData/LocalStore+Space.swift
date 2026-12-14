import Foundation
import GRDB

extension LocalStore {
    /// Free bytes under which a failed open or write is put down to a full disk (QA RES-2, RES-3).
    public static let lowSpaceBytes: Int64 = 100 << 20

    /// Whether the volume that holds the library is nearly full, so the app can say why the library could not open
    /// or a dictation was not saved. False when the free space cannot be read.
    public nonisolated var isLowOnSpace: Bool {
        Self.isLowOnSpace(availableBytes: Self.availableBytes(at: root))
    }

    static func isLowOnSpace(availableBytes: Int64?) -> Bool {
        guard let availableBytes else { return false }
        return availableBytes < lowSpaceBytes
    }

    /// The free bytes of the volume holding `url`, read from its nearest existing folder (the root may not exist
    /// yet); nil when unknown.
    static func availableBytes(at url: URL) -> Int64? {
        var folder = url
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
            folder.deleteLastPathComponent()
        }
        guard let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        else { return nil }
        return Int64(free)
    }
}

extension StoreError {
    /// Whether `error` is the disk running out of space: the store's `diskFull`, SQLite's `SQLITE_FULL`, or a file
    /// write's `ENOSPC`, including one `FileHandle` wraps as an underlying error, so a log can say `diskFull` instead
    /// of `other` (QA RES-2).
    public static func isDiskFull(_ error: any Error) -> Bool {
        if let error = error as? StoreError { return error == .diskFull }
        if let error = error as? DatabaseError { return error.resultCode == .SQLITE_FULL }
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? any Error else { return false }
        return isDiskFull(underlying)
    }
}
