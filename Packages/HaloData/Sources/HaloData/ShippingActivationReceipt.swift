import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Private activation protocol. The caller holds the destination lock for every operation.
struct ShippingActivationReceipt: Sendable {
    enum Step: String, Codable {
        case temporaryCreated, syncTemporary, temporarySynced, willPublish, published, syncParent, syncDevice
    }

    struct Mount: Sendable {
        let device: dev_t
        let volume: UUID?

        static func observe(_ parent: FileHandle) throws -> Self {
            let device = try ShippingStagingWorkspace.status(parent).st_dev
            return Self(device: device, volume: volumeUUID(for: parent, device: device))
        }

        // Darwin only returns volume attributes for a volume root. Verify the mountpoint's opened descriptor
        // against the pinned parent before using its UUID. A missing identity can still verify a legacy receipt.
        private static func volumeUUID(for parent: FileHandle, device: dev_t) -> UUID? {
            var mounted = statfs()
            guard fstatfs(parent.fileDescriptor, &mounted) == 0,
                withUnsafeBytes(of: mounted.f_fstypename, { $0.starts(with: "apfs\0".utf8) })
            else { return nil }
            let root = withUnsafePointer(to: &mounted.f_mntonname) {
                open(
                    UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self),
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard root >= 0 else { return nil }
            defer { close(root) }
            var rootInfo = stat()
            var rootMount = statfs()
            guard fstat(root, &rootInfo) == 0, rootInfo.st_dev == device, fstatfs(root, &rootMount) == 0,
                rootMount.f_fsid.val.0 == mounted.f_fsid.val.0, rootMount.f_fsid.val.1 == mounted.f_fsid.val.1
            else { return nil }

            var request = attrlist()
            request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            request.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            let wanted = UInt32(ATTR_VOL_CAPABILITIES) | UInt32(ATTR_VOL_UUID)
            request.volattr = UInt32(ATTR_VOL_INFO) | wanted
            // getattrlist packs these fields at 4-byte boundaries in attribute order.
            let maskOffset = MemoryLayout<UInt32>.size
            let capabilitiesOffset = maskOffset + MemoryLayout<attribute_set_t>.size
            let uuidOffset = capabilitiesOffset + MemoryLayout<vol_capabilities_attr_t>.size
            var reply = [UInt8](repeating: 0, count: uuidOffset + MemoryLayout<uuid_t>.size)
            return reply.withUnsafeMutableBytes { bytes -> UUID? in
                guard fgetattrlist(root, &request, bytes.baseAddress, bytes.count, 0) == 0,
                    Int(bytes.loadUnaligned(as: UInt32.self)) == bytes.count
                else { return nil }
                let returned = bytes.loadUnaligned(fromByteOffset: maskOffset, as: attribute_set_t.self)
                let caps = bytes.loadUnaligned(fromByteOffset: capabilitiesOffset, as: vol_capabilities_attr_t.self)
                let persistent = UInt32(VOL_CAP_FMT_PERSISTENTOBJECTIDS)
                guard returned.volattr & wanted == wanted, caps.valid.0 & caps.capabilities.0 & persistent != 0 else {
                    return nil
                }
                let uuid = bytes.loadUnaligned(fromByteOffset: uuidOffset, as: uuid_t.self)
                guard !withUnsafeBytes(of: uuid, { $0.allSatisfy { $0 == 0 } }) else { return nil }
                return UUID(uuid: uuid)
            }
        }
    }

    private typealias FS = ShippingStagingWorkspace
    private typealias Identity = ShippingLibraryLease.Identity
    static let name = "storage-layout-v1"
    private static let prefix = ".storage-layout-temporary-"
    private static let legacyHeader = Data("HALO_LAYOUT_V1\n".utf8)
    private static let header = Data("HALO_LAYOUT_V2\n".utf8)
    private static let length = header.count + SHA256.byteCount
    private let parent: FileHandle
    private let destination: URL
    private let parentID: Identity
    private let mount: Mount
    private let pair: ShippingKeyPairAuthority.Pair
    private let key: SymmetricKey

    init(parent: FileHandle, destination: URL, pair: ShippingKeyPairAuthority.Pair, mount: Mount) throws {
        self.mount = mount
        self.parent = parent
        self.destination = destination
        self.pair = pair
        parentID = Identity(try FS.status(parent))
        key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: pair.database), salt: pair.audio,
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

    private struct ObjectID: Encodable {
        let inode: ino_t
        let born: Int
        let nanoseconds: Int

        init(_ info: stat) {
            inode = info.st_ino
            born = info.st_birthtimespec.tv_sec
            nanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    private struct Binding<Object: Encodable>: Encodable {
        let version: Int
        let volume: UUID?
        let parent: Object
        let library: Object
        let database: Object
        let receipt: Object
    }

    // Active databases may be written. Authenticate their identity and the originally verified pair.
    private func message(library: FileHandle, receipt: FileHandle, legacy: Bool = false) throws -> Data {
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
        let parentInfo = try FS.status(parent)
        let databaseInfo = try FS.status(database)
        if legacy {
            func observed(_ value: stat) -> Identity {
                var info = value
                info.st_dev = mount.device
                return Identity(info)
            }
            // A nil volume is omitted, preserving the exact original sorted JSON.
            return try encoder.encode(
                Binding(
                    version: 1, volume: nil, parent: observed(parentInfo), library: observed(libraryInfo),
                    database: observed(databaseInfo), receipt: observed(receiptInfo)))
        }
        guard let volume = mount.volume else { throw StoreError.invalidPath }
        return try Self.header
            + encoder.encode(
                Binding(
                    version: 2, volume: volume, parent: ObjectID(parentInfo), library: ObjectID(libraryInfo),
                    database: ObjectID(databaseInfo), receipt: ObjectID(receiptInfo)))
    }

    private func matches(_ file: FileHandle, library: FileHandle, allowLegacy: Bool = false) throws -> Bool {
        let info = try FS.status(file)
        guard info.st_size == Self.length else { return false }
        var bytes = Data(count: Self.length)
        let read = bytes.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard read == Self.length else { throw StoreError.fileSystem }
        let legacy = allowLegacy && bytes.starts(with: Self.legacyHeader)
        guard legacy || bytes.starts(with: Self.header) else { return false }
        return try HMAC<SHA256>.isValidAuthenticationCode(
            bytes.dropFirst(Self.header.count),
            authenticating: message(library: library, receipt: file, legacy: legacy),
            using: key)
    }

    final class CommittedLibrary: Sendable {
        private struct Inputs {
            let lease: ShippingLibraryLease
            let activation: ShippingActivationReceipt
            let receipt: FileHandle
            let database: FileHandle
        }

        let databaseURL: URL
        private let available: Mutex<Inputs?>

        fileprivate init(
            databaseURL: URL, lease: ShippingLibraryLease, activation: ShippingActivationReceipt,
            receipt: FileHandle, database: FileHandle
        ) {
            self.databaseURL = databaseURL
            available = Mutex(Inputs(lease: lease, activation: activation, receipt: receipt, database: database))
        }

        /// The caller must keep the hierarchy stable against nonparticipating writers during SQLite open.
        func takeWriter() throws -> (lease: ShippingLibraryLease, pair: ShippingKeyPairAuthority.Pair) {
            guard
                let inputs = available.withLock({ inputs in
                    let value = inputs
                    inputs = nil
                    return value
                })
            else { throw StoreError.notOpen }

            let library = inputs.lease.library
            try inputs.activation.verify(library: library, receipt: inputs.receipt)
            let opened = try FS.status(inputs.database)
            guard try FS.named("halo.db", in: library).map(Identity.init) == Identity(opened) else {
                throw StoreError.invalidPath
            }
            for name in [
                "halo.db-wal", "halo.db-shm", "halo.db-journal", "recovery.bin",
                DictationJournalDatabase.filename, DictationJournalDatabase.filename + "-journal",
            ] {
                if try FS.named(name, in: library) != nil {
                    _ = try FS.openPrivateFile(name, in: library, device: opened.st_dev)
                }
            }
            for folder in ShippingRelocationSource.audioFolders + ["PendingDictationAudio"] {
                guard let directory = try ShippingLibraryLease.openDirectory(folder, in: library.fileDescriptor)
                else { continue }
                try FS.checkPrivate(FS.status(directory), directory: true, device: opened.st_dev)
                for name in try FS.names(directory) {
                    guard ShippingRelocationSource.isAudioFile(name) else {
                        throw StoreError.invalidPath
                    }
                    _ = try FS.openPrivateFile(name, in: directory, device: opened.st_dev)
                }
            }
            if let info = try FS.named("Exports.tmp", in: library) {
                try FS.checkPrivate(info, directory: true, device: opened.st_dev)
            }
            if try LocalStore.headerIsPlaintext(inputs.database) { throw StoreError.plaintextDatabase }
            // Closing a separate descriptor can release this process's POSIX locks on the file.
            try inputs.database.close()
            return (inputs.lease, inputs.activation.pair)
        }
    }

    func committed(sync: (Int32, Step) -> Int32, checkpoint: (Step) throws -> Void) throws -> CommittedLibrary? {
        guard try FS.named(Self.name, in: parent) != nil else {
            guard mount.volume != nil else { throw StoreError.invalidPath }
            return nil
        }
        guard let library = try ShippingLibraryLease.openDirectory(FS.finalName, in: parent.fileDescriptor) else {
            throw StoreError.invalidPath
        }
        let lease = try ShippingLibraryLease(library)
        let receipt = try FS.openPrivateFile(Self.name, in: parent, device: parentID.device)
        let database = try FS.openPrivateFile("halo.db", in: library, device: parentID.device)
        let url = try finish(library: library, receipt: receipt, sync: sync, checkpoint: checkpoint)
        return CommittedLibrary(databaseURL: url, lease: lease, activation: self, receipt: receipt, database: database)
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

    private func verify(library: FileHandle, receipt: FileHandle) throws {
        let names = Set(try FS.names(parent))
        guard names.contains(Self.name), names.contains(FS.finalName),
            try FS.named(Self.name, in: parent).map(Identity.init) == Identity(try FS.status(receipt)),
            try matches(receipt, library: library, allowLegacy: true)
        else { throw StoreError.invalidPath }
    }

    private func finish(
        library: FileHandle, receipt: FileHandle,
        sync: (Int32, Step) -> Int32, checkpoint: (Step) throws -> Void
    ) throws -> URL {
        try verify(library: library, receipt: receipt)
        try checkpoint(.syncParent)
        guard sync(parent.fileDescriptor, .syncParent) == 0 else { throw StoreError.fileSystem }
        try checkpoint(.syncDevice)
        guard sync(receipt.fileDescriptor, .syncDevice) == 0 else { throw StoreError.fileSystem }
        try verify(library: library, receipt: receipt)
        return destination.appending(path: FS.finalName + "/halo.db")
    }
}
