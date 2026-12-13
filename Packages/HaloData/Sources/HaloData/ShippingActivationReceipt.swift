import CryptoKit
import Darwin
import Foundation

/// Private activation protocol. The caller holds the destination lock for every operation.
struct ShippingActivationReceipt {
    enum Step: String, Codable {
        case temporaryCreated, syncTemporary, temporarySynced, willPublish, published, syncParent, syncDevice
    }

    private typealias FS = ShippingStagingWorkspace
    private typealias Identity = ShippingLibraryLease.Identity
    static let name = "storage-layout-v1"
    private static let prefix = ".storage-layout-temporary-"
    private static let header = Data("HALO_LAYOUT_V1\n".utf8)
    private static let length = header.count + SHA256.byteCount
    private let parent: FileHandle
    private let destination: URL
    private let parentID: Identity
    private let key: SymmetricKey

    init(parent: FileHandle, destination: URL, database: Data, audio: Data) throws {
        self.parent = parent
        self.destination = destination
        parentID = Identity(try FS.status(parent))
        key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: database), salt: audio,
            info: Data("io.github.camkeith.halo.storage-layout-v1".utf8), outputByteCount: 32)
    }

    static func isTemporary(_ name: String) -> Bool {
        let suffix = String(name.dropFirst(prefix.count))
        return name.hasPrefix(prefix) && UUID(uuidString: suffix)?.uuidString.lowercased() == suffix
    }

    static func checkTemporary(_ name: String, in parent: FileHandle) throws {
        guard let info = try FS.named(name, in: parent), (0...Int64(length)).contains(info.st_size) else {
            throw StoreError.invalidPath
        }
        try FS.checkPrivate(info, directory: false, device: FS.status(parent).st_dev)
    }

    static func sync(_ fd: Int32, _ step: Step) -> Int32 {
        step == .syncParent ? fsync(fd) : fcntl(fd, F_FULLFSYNC)
    }

    private struct Binding: Encodable {
        let version = 1
        let parent: Identity
        let library: Identity
        let database: Identity
        let receipt: Identity
    }

    // Active databases may be written. Authenticate their identity and the originally verified pair.
    private func message(library: FileHandle, receipt: FileHandle) throws -> Data {
        let libraryInfo = try FS.status(library)
        try FS.checkPrivate(libraryInfo, directory: true, device: parentID.device)
        guard let namedRoot = try FS.named(destination.path, in: parent), Identity(namedRoot) == parentID,
            try FS.named(FS.finalName, in: parent).map(Identity.init) == Identity(libraryInfo)
        else { throw StoreError.invalidPath }
        try FS.checkPrivate(namedRoot, directory: true, device: parentID.device)
        guard try FS.names(library).contains("halo.db") else { throw StoreError.invalidPath }
        let database = try FS.openPrivateFile("halo.db", in: library, device: parentID.device)
        let receiptInfo = try FS.status(receipt)
        try FS.checkPrivate(receiptInfo, directory: false, device: parentID.device)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(
            Binding(
                parent: parentID, library: Identity(libraryInfo),
                database: Identity(try FS.status(database)), receipt: Identity(receiptInfo)))
    }

    private func matches(_ file: FileHandle, library: FileHandle) throws -> Bool {
        let info = try FS.status(file)
        guard info.st_size == Self.length else { return false }
        var bytes = Data(count: Self.length)
        let read = bytes.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard read == Self.length else { throw StoreError.fileSystem }
        return try bytes.starts(with: Self.header)
            && HMAC<SHA256>.isValidAuthenticationCode(
                bytes.dropFirst(Self.header.count), authenticating: message(library: library, receipt: file), using: key
            )
    }

    func committed(sync: (Int32, Step) -> Int32, checkpoint: (Step) throws -> Void) throws -> URL? {
        guard try FS.named(Self.name, in: parent) != nil else { return nil }
        guard let library = try ShippingLibraryLease.openDirectory(FS.finalName, in: parent.fileDescriptor) else {
            throw StoreError.invalidPath
        }
        let lease = try ShippingLibraryLease(library)
        defer { withExtendedLifetime(lease) {} }
        let receipt = try FS.openPrivateFile(Self.name, in: parent, device: parentID.device)
        return try finish(library: library, receipt: receipt, sync: sync, checkpoint: checkpoint)
    }

    func publish(
        library: FileHandle, revalidate: () throws -> Void,
        sync: (Int32, Step) -> Int32, checkpoint: (Step) throws -> Void
    ) throws -> URL {
        var temporary: (String, FileHandle)?
        for name in try FS.names(parent) where Self.isTemporary(name) {
            try Self.checkTemporary(name, in: parent)
            let file = try FS.openPrivateFile(name, in: parent, device: parentID.device)
            if try matches(file, library: library) {
                guard temporary == nil else { throw StoreError.invalidPath }
                temporary = (name, file)
            }
        }
        if temporary == nil {
            let name = Self.prefix + UUID().uuidString.lowercased()
            let fd = openat(parent.fileDescriptor, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw StoreError.fileSystem }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard fchmod(fd, 0o600) == 0 else { throw StoreError.fileSystem }
            do {
                try checkpoint(.temporaryCreated)
                let mac = HMAC<SHA256>.authenticationCode(for: try message(library: library, receipt: file), using: key)
                try file.write(contentsOf: Self.header + Data(mac))
            } catch {
                // Only this invocation's still-empty named inode can be retired without an authentication tag.
                if let named = try? FS.named(name, in: parent), named.st_size == 0, named.st_nlink == 1,
                    let opened = try? FS.status(file), Identity(named) == Identity(opened)
                {
                    _ = unlinkat(parent.fileDescriptor, name, 0)
                }
                throw error
            }
            temporary = (name, file)
        }
        guard let (name, file) = temporary, try matches(file, library: library) else { throw StoreError.invalidPath }
        try checkpoint(.syncTemporary)
        guard sync(file.fileDescriptor, .syncTemporary) == 0 else { throw StoreError.fileSystem }
        try checkpoint(.temporarySynced)
        try checkpoint(.willPublish)
        try revalidate()
        guard try FS.named(name, in: parent).map(Identity.init) == Identity(try FS.status(file)),
            try matches(file, library: library)
        else { throw StoreError.invalidPath }
        try FS.move(name, from: parent, to: Self.name, in: parent)
        try checkpoint(.published)
        return try finish(library: library, receipt: file, sync: sync, checkpoint: checkpoint)
    }

    private func finish(
        library: FileHandle, receipt: FileHandle,
        sync: (Int32, Step) -> Int32, checkpoint: (Step) throws -> Void
    ) throws -> URL {
        func verify() throws {
            let names = Set(try FS.names(parent))
            guard names.contains(Self.name), names.contains(FS.finalName),
                try FS.named(Self.name, in: parent).map(Identity.init) == Identity(try FS.status(receipt)),
                try matches(receipt, library: library)
            else { throw StoreError.invalidPath }
        }
        try verify()
        try checkpoint(.syncParent)
        guard sync(parent.fileDescriptor, .syncParent) == 0 else { throw StoreError.fileSystem }
        try checkpoint(.syncDevice)
        guard sync(receipt.fileDescriptor, .syncDevice) == 0 else { throw StoreError.fileSystem }
        try verify()
        return destination.appending(path: FS.finalName + "/halo.db")
    }
}
