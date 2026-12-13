import Darwin
import Foundation

/// A preexisting, owner-only relocation workspace under trusted, stable ancestors. Only participating
/// stagers may modify it. The source must also have quiesced its nonparticipating legacy writers.
struct ShippingStagingWorkspace {
    enum Checkpoint {
        case prepared, copied
    }

    private struct Identity: Codable, Equatable {
        let device: dev_t
        let inode: ino_t
        let born: Int
        let nanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            born = info.st_birthtimespec.tv_sec
            nanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    // The attribute survives partially completed cleanup, including removal of the payload itself.
    private struct Claim: Codable, Equatable {
        let version: Int
        let source: Identity
        let workspace: Identity
        let wrapper: Identity
        let payload: Identity
        let audio: [String: Identity]
    }

    private struct Entry {
        let parent: FileHandle
        let name: String
        let identity: Identity
        let isDirectory: Bool

        func validate() throws {
            guard let info = try named(name, in: parent), Identity(info) == identity else {
                throw StoreError.invalidPath
            }
            try checkPrivate(info, directory: isDirectory, device: identity.device)
        }

        func remove() throws {
            try validate()
            guard unlinkat(parent.fileDescriptor, name, isDirectory ? AT_REMOVEDIR : 0) == 0 else {
                throw StoreError.fileSystem
            }
        }
    }

    private static let attribute = "io.github.camkeith.halo.private-stage-v1"
    private let url: URL
    private let root: FileHandle
    private let workspaceID: Identity
    private let sourceID: Identity

    static func stage(
        from source: ShippingRelocationSource, in workspace: URL, key: Data,
        checkpoint: (Checkpoint) throws -> Void = { _ in }
    ) throws -> URL {
        guard workspace.isFileURL, workspace.lastPathComponent == "relocation-workspace" else {
            throw StoreError.invalidPath
        }
        let lease = try ShippingLibraryLease.open(at: workspace)
        defer { withExtendedLifetime((source, lease)) {} }
        let info = try status(lease.library)
        try checkPrivate(info, directory: true, device: info.st_dev)
        let instance = Self(
            url: workspace, root: lease.library, workspaceID: Identity(info),
            sourceID: Identity(try status(source.libraryDirectory)))
        try checkAncestry(lease.library, excluding: instance.sourceID, rejectLibrary: true)
        try checkAncestry(source.libraryDirectory, excluding: instance.workspaceID, rejectLibrary: false)
        try instance.checkWorkspace()
        if let pending = try instance.directory("pending", in: lease.library) {
            try instance.discard(pending)
        }
        return try instance.copy(from: source, key: key, checkpoint: checkpoint)
    }

    private func copy(
        from source: ShippingRelocationSource, key: Data, checkpoint: (Checkpoint) throws -> Void
    ) throws -> URL {
        let preparing = ".prepare-" + UUID().uuidString.lowercased()
        var created: [(Entry, FileHandle)] = []
        var claimed = false
        defer { if !claimed { try? discardEmptyPreparation(created) } }
        func prepare(_ name: String, in parent: FileHandle) throws -> FileHandle {
            let handle = try create(name, in: parent)
            let entry = Entry(
                parent: parent, name: name, identity: Identity(try Self.status(handle)), isDirectory: true)
            created.append((entry, handle))
            return handle
        }
        let wrapper = try prepare(preparing, in: root)
        let payload = try prepare("payload", in: wrapper)
        let temporary = url.appending(path: preparing + "/payload")
        var audio: [String: Identity] = [:]
        let folders = try ShippingDatabaseSnapshot.prepareAudioDirectories(from: source, in: temporary) { folder in
            let name = folder.lastPathComponent
            audio[name] = Identity(try Self.status(prepare(name, in: payload)))
        }
        let claim = Claim(
            version: 1, source: sourceID, workspace: workspaceID, wrapper: Identity(try Self.status(wrapper)),
            payload: Identity(try Self.status(payload)), audio: audio)
        let encoded = try JSONEncoder().encode(claim)
        let set = encoded.withUnsafeBytes {
            fsetxattr(wrapper.fileDescriptor, Self.attribute, $0.baseAddress, $0.count, 0, XATTR_CREATE)
        }
        guard set == 0 else { throw StoreError.fileSystem }
        try checkpoint(.prepared)
        try validateRoot()
        try validateEmptyPreparation(created)
        guard try readClaim(wrapper) == claim else { throw StoreError.invalidPath }
        try Self.move(preparing, from: root, to: "pending", in: root)
        claimed = true

        // No ciphertext is written until a pinned, recoverable pending name exists.
        let active = url.appending(path: "pending/payload")
        var mayDiscard = true
        do {
            let payloadLease = try ShippingLibraryLease(payload)
            defer { withExtendedLifetime(payloadLease) {} }
            try validateBinding(wrapper, claim: claim)
            _ = try inventory(payload, claim: claim, requireAllFolders: true)
            let destinations = folders.map { active.appending(path: $0.lastPathComponent, directoryHint: .isDirectory) }
            _ = try ShippingDatabaseSnapshot.populate(
                from: source, in: active, audioDirectories: destinations, key: key
            ) {
                let copied = try inventory(payload, claim: claim, requireAllFolders: true)
                mayDiscard = false
                let callback = Result { try checkpoint(.copied) }
                try validateBinding(wrapper, claim: claim)
                let current = try inventory(payload, claim: claim, requireAllFolders: true)
                guard copied.elementsEqual(current, by: { $0.name == $1.name && $0.identity == $1.identity }) else {
                    // A same-shaped substituted leaf could pass the allowlist on a later retry.
                    guard fremovexattr(wrapper.fileDescriptor, Self.attribute, 0) == 0 else {
                        throw StoreError.fileSystem
                    }
                    throw StoreError.invalidPath
                }
                mayDiscard = true
                try callback.get()
            }
            try validateBinding(wrapper, claim: claim)
            _ = try inventory(payload, claim: claim, requireAllFolders: true)
            try Self.move("payload", from: wrapper, to: "ready", in: root)
        } catch {
            // A regular error may discard our own still-bound tree. Ambiguous or busy state remains for inspection.
            if mayDiscard, (try? validateBinding(wrapper, claim: claim)) != nil { try? discard(wrapper) }
            throw error
        }
        try Entry(parent: root, name: "pending", identity: claim.wrapper, isDirectory: true).remove()
        return url.appending(path: "ready/halo.db")
    }

    private func discardEmptyPreparation(_ created: [(Entry, FileHandle)]) throws {
        try validateRoot()
        try validateEmptyPreparation(created)
        for (entry, _) in created.reversed() { try entry.remove() }
    }

    private func validateEmptyPreparation(_ created: [(Entry, FileHandle)]) throws {
        // Only handles created on this call qualify. Refuse the entire cleanup if a name or its contents changed.
        for (entry, handle) in created {
            let expected = created.compactMap { child, _ in child.parent === handle ? child.name : nil }
            try entry.validate()
            guard Set(try Self.names(handle)) == Set(expected) else { throw StoreError.invalidPath }
        }
    }

    private func validateRoot() throws {
        var info = stat()
        guard fstatat(AT_FDCWD, url.path, &info, AT_SYMLINK_NOFOLLOW) == 0, Identity(info) == workspaceID else {
            throw StoreError.invalidPath
        }
        try Self.checkPrivate(info, directory: true, device: workspaceID.device)
    }

    private func validateBinding(_ wrapper: FileHandle, claim: Claim) throws {
        try validateRoot()
        guard try Self.named("pending", in: root).map(Identity.init) == claim.wrapper,
            try Self.named("payload", in: wrapper).map(Identity.init) == claim.payload,
            try readClaim(wrapper) == claim, try Self.names(wrapper) == ["payload"]
        else { throw StoreError.invalidPath }
        try checkWorkspace()
    }

    private func checkWorkspace() throws {
        for name in try Self.names(root) where name != "pending" {
            let prefix = ".prepare-"
            let suffix = String(name.dropFirst(prefix.count))
            guard name.hasPrefix(prefix), UUID(uuidString: suffix)?.uuidString.lowercased() == suffix,
                let wrapper = try directory(name, in: root),
                Set(try Self.names(wrapper)).isSubset(of: ["payload"])
            else { throw StoreError.invalidPath }
            // Death before claim publication can leave empty directory scaffolding. Never adopt or sweep it.
            if let payload = try directory("payload", in: wrapper) {
                for folder in try Self.names(payload) {
                    guard ShippingRelocationSource.audioFolders.contains(folder),
                        let child = try directory(folder, in: payload), try Self.names(child).isEmpty
                    else { throw StoreError.invalidPath }
                }
            }
        }
    }

    private func discard(_ wrapper: FileHandle) throws {
        let claim = try readClaim(wrapper)
        guard claim.version == 1, claim.workspace == workspaceID, claim.source == sourceID,
            claim.wrapper == Identity(try Self.status(wrapper)), claim.payload.device == workspaceID.device,
            Set(claim.audio.keys).isSubset(of: ShippingRelocationSource.audioFolders),
            Set(try Self.names(wrapper)).isSubset(of: ["payload"])
        else { throw StoreError.invalidPath }
        var entries: [Entry] = []
        var payloadLease: ShippingLibraryLease?
        if let payload = try directory("payload", in: wrapper) {
            guard Identity(try Self.status(payload)) == claim.payload else { throw StoreError.invalidPath }
            payloadLease = try ShippingLibraryLease(payload)
            entries = try inventory(payload, claim: claim, requireAllFolders: false)
            entries.append(Entry(parent: wrapper, name: "payload", identity: claim.payload, isDirectory: true))
        }
        defer { withExtendedLifetime(payloadLease) {} }
        entries.append(Entry(parent: root, name: "pending", identity: claim.wrapper, isDirectory: true))
        // Validate the entire tree before the first removal. A later interruption keeps the claim on its wrapper.
        for entry in entries { try entry.remove() }
    }

    private func inventory(_ payload: FileHandle, claim: Claim, requireAllFolders: Bool) throws -> [Entry] {
        var entries: [Entry] = []
        let names = try Self.names(payload).sorted()
        if requireAllFolders && !Set(claim.audio.keys).isSubset(of: names) { throw StoreError.invalidPath }
        for name in names {
            if let expected = claim.audio[name] {
                guard let child = try directory(name, in: payload), Identity(try Self.status(child)) == expected else {
                    throw StoreError.invalidPath
                }
                for leaf in try Self.names(child).sorted() {
                    guard ShippingRelocationSource.isAudioFile(leaf) else {
                        throw StoreError.invalidPath
                    }
                    entries.append(try regular(leaf, in: child))
                }
                entries.append(Entry(parent: payload, name: name, identity: expected, isDirectory: true))
            } else {
                guard ["halo.db", "halo.db-wal", "halo.db-shm", "halo.db-journal", "recovery.bin"].contains(name)
                else { throw StoreError.invalidPath }
                entries.append(try regular(name, in: payload))
            }
        }
        return entries
    }

    private func regular(_ name: String, in parent: FileHandle) throws -> Entry {
        guard let info = try Self.named(name, in: parent) else { throw StoreError.invalidPath }
        try Self.checkPrivate(info, directory: false, device: workspaceID.device)
        return Entry(parent: parent, name: name, identity: Identity(info), isDirectory: false)
    }

    private func readClaim(_ wrapper: FileHandle) throws -> Claim {
        let fd = wrapper.fileDescriptor
        let size = fgetxattr(fd, Self.attribute, nil, 0, 0, 0)
        guard (1...4096).contains(size) else { throw StoreError.invalidPath }
        var bytes = Data(count: size)
        let read = bytes.withUnsafeMutableBytes { fgetxattr(fd, Self.attribute, $0.baseAddress, size, 0, 0) }
        guard read == size, let decoded = try? JSONDecoder().decode(Claim.self, from: bytes) else {
            throw StoreError.invalidPath
        }
        return decoded
    }

    private static func checkAncestry(_ start: FileHandle, excluding other: Identity, rejectLibrary: Bool) throws {
        var current = start
        while true {
            let id = Identity(try status(current))
            guard id != other else { throw StoreError.invalidPath }
            if rejectLibrary {
                guard try named("halo.db", in: current) == nil, try named("storage-layout-v1", in: current) == nil
                else { throw StoreError.invalidPath }
            }
            guard let parent = try ShippingLibraryLease.openDirectory("..", in: current.fileDescriptor) else {
                throw StoreError.invalidPath
            }
            if Identity(try status(parent)) == id { return }
            current = parent
        }
    }

    private func create(_ name: String, in parent: FileHandle) throws -> FileHandle {
        guard mkdirat(parent.fileDescriptor, name, 0o700) == 0,
            let handle = try directory(name, in: parent)
        else { throw StoreError.fileSystem }
        return handle
    }

    private func directory(_ name: String, in parent: FileHandle) throws -> FileHandle? {
        guard let handle = try ShippingLibraryLease.openDirectory(name, in: parent.fileDescriptor) else { return nil }
        try Self.checkPrivate(Self.status(handle), directory: true, device: workspaceID.device)
        return handle
    }

    private static func checkPrivate(_ info: stat, directory: Bool, device: dev_t) throws {
        guard info.st_dev == device, info.st_uid == geteuid(),
            info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
            info.st_mode & 0o7777 == (directory ? 0o700 : 0o600),
            directory || info.st_nlink == 1
        else { throw StoreError.invalidPath }
    }

    private static func move(_ name: String, from source: FileHandle, to newName: String, in parent: FileHandle) throws
    {
        guard renameatx_np(source.fileDescriptor, name, parent.fileDescriptor, newName, UInt32(RENAME_EXCL)) == 0 else {
            throw StoreError.fileSystem
        }
    }

    private static func names(_ directory: FileHandle) throws -> [String] {
        try ShippingRelocationSource.names(in: directory.fileDescriptor)
    }

    private static func status(_ handle: FileHandle) throws -> stat {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw StoreError.fileSystem }
        return info
    }

    private static func named(_ name: String, in parent: FileHandle) throws -> stat? {
        var info = stat()
        if fstatat(parent.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        if errno == ENOENT { return nil }
        throw StoreError.fileSystem
    }
}
