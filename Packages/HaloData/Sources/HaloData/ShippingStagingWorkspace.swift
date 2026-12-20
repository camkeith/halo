import CryptoKit
import Darwin
import Foundation
import GRDB

/// A preexisting, owner-only relocation workspace under trusted, stable ancestors. Only participating
/// stagers may modify it. The source must also have quiesced its nonparticipating legacy writers.
struct ShippingStagingWorkspace {
    enum Checkpoint {
        case prepared, copied, published
    }

    private typealias Identity = ShippingLibraryLease.Identity

    // The attribute survives partially completed cleanup, including removal of the payload itself.
    private struct Claim: Codable, Equatable {
        let version: Int
        let source: Identity
        let workspace: Identity
        let wrapper: Identity
        let payload: Identity
        let audio: [String: Identity]
        /// Only a pending copy may contain this temporary encrypted verification input.
        let checkingJournal: Bool?
    }

    private struct ReadySeal: Codable, Equatable {
        let claim: Claim
        let signature: Data
    }

    private struct Entry {
        let parent: FileHandle
        let name: String
        let identity: Identity
        let isDirectory: Bool
        var fileGeneration: ShippingRelocationSource.FileGeneration?

        func validate() throws {
            guard let info = try named(name, in: parent), Identity(info) == identity else {
                throw StoreError.invalidPath
            }
            try checkPrivate(info, directory: isDirectory, device: identity.device)
            if let fileGeneration, ShippingRelocationSource.FileGeneration(info) != fileGeneration {
                throw StoreError.invalidPath
            }
        }

        func openFile() throws -> FileHandle {
            guard let fileGeneration else { throw StoreError.invalidPath }
            let fd = openat(parent.fileDescriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw StoreError.fileSystem }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let opened = try status(file)
            try checkPrivate(opened, directory: false, device: identity.device)
            guard Identity(opened) == identity, ShippingRelocationSource.FileGeneration(opened) == fileGeneration else {
                throw StoreError.invalidPath
            }
            return file
        }

        func remove() throws {
            try validate()
            guard unlinkat(parent.fileDescriptor, name, isDirectory ? AT_REMOVEDIR : 0) == 0 else {
                throw StoreError.fileSystem
            }
        }
    }

    private static let attribute = "io.github.camkeith.halo.private-stage-v1"
    private static let readyAttribute = "io.github.camkeith.halo.private-ready-v1"
    private let url: URL
    private let root: FileHandle
    private let workspaceID: Identity
    private let sourceID: Identity

    static func stage(
        from source: ShippingRelocationSource, in workspace: URL, key: Data,
        checkpoint: (Checkpoint) throws -> Void = { _ in }
    ) throws -> URL {
        try withWorkspace(from: source, in: workspace) { instance in
            try instance.checkWorkspace()
            if let pending = try instance.directory("pending", in: instance.root) {
                try instance.discard(pending)
            }
            return try instance.copy(from: source, key: key, checkpoint: checkpoint)
        }
    }

    /// The validated read runs while the source, workspace and ready directory remain leased.
    static func withRecognizedReady<T>(
        from source: ShippingRelocationSource, in workspace: URL, key: Data, read: (URL) throws -> T
    ) throws -> T {
        try withWorkspace(from: source, in: workspace) { instance in
            try instance.checkWorkspace(recognizingReady: true)
            guard let ready = try instance.directory("ready", in: instance.root) else { throw StoreError.invalidPath }
            let lease = try ShippingLibraryLease(ready)
            defer { withExtendedLifetime(lease) {} }
            let directory = workspace.appending(path: "ready")
            _ = try instance.authenticate(
                ready, at: directory, named: "ready", in: instance.root, from: source, key: key)
            return try read(directory.appending(path: "halo.db"))
        }
    }

    private static func withWorkspace<T>(
        from source: ShippingRelocationSource, in workspace: URL, use: (Self) throws -> T
    ) throws -> T {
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
        return try use(instance)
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
            payload: Identity(try Self.status(payload)), audio: audio,
            checkingJournal: source.hasDictationJournal ? true : nil)
        try Self.writeAttribute(Self.attribute, value: claim, to: wrapper)
        try checkpoint(.prepared)
        try validateRoot()
        try validateEmptyPreparation(created)
        guard try Self.readAttribute(Self.attribute, from: wrapper) == claim else { throw StoreError.invalidPath }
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
                // A recording's backup exclusion can move its ctime once, by a fraction of a millisecond,
                // after the copy has returned. Wait until two reads agree, then require the checkpoint to
                // leave that picture unchanged. A later ctime move is still a substituted leaf.
                let copied = try stableCopiedInventory(payload, claim: claim)
                mayDiscard = false
                let callback = Result { try checkpoint(.copied) }
                try validateBinding(wrapper, claim: claim)
                let current = try inventory(payload, claim: claim, requireAllFolders: true)
                guard Self.sameInventory(copied, current) else {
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
            let message = try sealMessage(from: source, payload: payload, at: active, claim: claim)
            let signature = HMAC<SHA256>.authenticationCode(for: message, using: Self.signingKey(key))
            let seal = ReadySeal(claim: claim, signature: Data(signature))
            try Self.writeAttribute(Self.readyAttribute, value: seal, to: payload)
            guard try Self.readAttribute(Self.readyAttribute, from: payload) == seal else {
                throw StoreError.invalidPath
            }
            try validateBinding(wrapper, claim: claim)
            try Self.move("payload", from: wrapper, to: "ready", in: root)
            try checkpoint(.published)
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
            try Self.readAttribute(Self.attribute, from: wrapper) == claim, try Self.names(wrapper) == ["payload"]
        else { throw StoreError.invalidPath }
        try checkWorkspace()
    }

    private func checkWorkspace(recognizingReady: Bool = false) throws {
        for name in try Self.names(root) where name != "pending" && !(recognizingReady && name == "ready") {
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
        let claim: Claim = try Self.readAttribute(Self.attribute, from: wrapper)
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

    /// Two matching inventories, 10 ms apart. A ctime-only change is the exclusion attribute finishing.
    /// Any other change, or a ctime that is still moving at 200 ms, is refused.
    private func stableCopiedInventory(_ payload: FileHandle, claim: Claim) throws -> [Entry] {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(200))
        var previous = try inventory(payload, claim: claim, requireAllFolders: true)
        while true {
            usleep(10_000)
            let current = try inventory(payload, claim: claim, requireAllFolders: true)
            if Self.sameInventory(previous, current) { return current }
            guard Self.ctimeOnly(previous, current) else { throw StoreError.invalidPath }
            if ContinuousClock.now >= deadline { throw StoreError.invalidPath }
            previous = current
        }
    }

    private static func sameInventory(_ copied: [Entry], _ current: [Entry]) -> Bool {
        copied.elementsEqual(
            current,
            by: { $0.name == $1.name && $0.identity == $1.identity && $0.fileGeneration == $1.fileGeneration })
    }

    /// Same leaves, inodes, sizes and modification times. Only the status-change time moved.
    private static func ctimeOnly(_ copied: [Entry], _ current: [Entry]) -> Bool {
        guard copied.count == current.count else { return false }
        for (left, right) in zip(copied, current) {
            guard left.name == right.name, left.identity == right.identity else { return false }
            switch (left.fileGeneration, right.fileGeneration) {
            case (nil, nil):
                break
            case (let before?, let after?):
                guard before.device == after.device, before.inode == after.inode, before.size == after.size,
                    before.modifiedSeconds == after.modifiedSeconds,
                    before.modifiedNanoseconds == after.modifiedNanoseconds
                else { return false }
            default:
                return false
            }
        }
        return true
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
                let journal =
                    !requireAllFolders && claim.checkingJournal == true && name == DictationJournalDatabase.filename
                guard
                    journal
                        || ["halo.db", "halo.db-wal", "halo.db-shm", "halo.db-journal", "recovery.bin"].contains(name)
                else { throw StoreError.invalidPath }
                entries.append(try regular(name, in: payload))
            }
        }
        return entries
    }

    private func regular(_ name: String, in parent: FileHandle) throws -> Entry {
        guard let info = try Self.named(name, in: parent) else { throw StoreError.invalidPath }
        try Self.checkPrivate(info, directory: false, device: workspaceID.device)
        return Entry(
            parent: parent, name: name, identity: Identity(info), isDirectory: false,
            fileGeneration: ShippingRelocationSource.FileGeneration(info))
    }

    private static func writeAttribute<T: Encodable>(_ name: String, value: T, to handle: FileHandle) throws {
        let encoded = try JSONEncoder().encode(value)
        let result = encoded.withUnsafeBytes {
            fsetxattr(handle.fileDescriptor, name, $0.baseAddress, $0.count, 0, XATTR_CREATE)
        }
        guard result == 0 else { throw StoreError.fileSystem }
    }

    private static func readAttribute<T: Decodable>(_ name: String, from handle: FileHandle) throws -> T {
        let fd = handle.fileDescriptor
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        guard (1...4096).contains(size) else { throw StoreError.invalidPath }
        var bytes = Data(count: size)
        let read = bytes.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, size, 0, 0) }
        guard read == size, let decoded = try? JSONDecoder().decode(T.self, from: bytes) else {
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

    static func checkPrivate(_ info: stat, directory: Bool, device: dev_t) throws {
        guard info.st_dev == device, info.st_uid == geteuid(),
            info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
            info.st_mode & 0o7777 == (directory ? 0o700 : 0o600),
            directory || info.st_nlink == 1
        else { throw StoreError.invalidPath }
    }

    static func move(_ name: String, from source: FileHandle, to newName: String, in parent: FileHandle) throws {
        guard renameatx_np(source.fileDescriptor, name, parent.fileDescriptor, newName, UInt32(RENAME_EXCL)) == 0 else {
            throw StoreError.fileSystem
        }
    }

    static func names(_ directory: FileHandle) throws -> [String] {
        try ShippingRelocationSource.names(in: directory.fileDescriptor)
    }

    static func status(_ handle: FileHandle) throws -> stat {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw StoreError.fileSystem }
        return info
    }

    static func named(_ name: String, in parent: FileHandle) throws -> stat? {
        var info = stat()
        if fstatat(parent.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        if errno == ENOENT { return nil }
        throw StoreError.fileSystem
    }
}

extension ShippingStagingWorkspace {
    private static func signingKey(_ key: Data, purpose: String = readyAttribute) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key), info: Data(purpose.utf8), outputByteCount: 32)
    }

    private func authenticate(
        _ payload: FileHandle, at location: URL, named name: String, in parent: FileHandle,
        from source: ShippingRelocationSource, key: Data
    ) throws -> ReadySeal {
        let seal: ReadySeal = try Self.readAttribute(Self.readyAttribute, from: payload)
        try validateReady(payload, named: name, in: parent, seal: seal)
        let message = try sealMessage(from: source, payload: payload, at: location, claim: seal.claim)
        guard
            HMAC<SHA256>.isValidAuthenticationCode(seal.signature, authenticating: message, using: Self.signingKey(key))
        else { throw StoreError.invalidPath }
        try validateReady(payload, named: name, in: parent, seal: seal)
        return seal
    }

    private func validateReady(_ ready: FileHandle, named name: String, in parent: FileHandle, seal: ReadySeal) throws {
        let claim = seal.claim
        try validateRoot()
        try checkWorkspace(recognizingReady: name == "ready")
        let info = try Self.status(ready)
        try Self.checkPrivate(info, directory: true, device: workspaceID.device)
        guard claim.version == 1, claim.source == sourceID, claim.workspace == workspaceID,
            claim.payload == Identity(info),
            try Self.named(name, in: parent).map(Identity.init) == claim.payload,
            Set(claim.audio.keys).isSubset(of: ShippingRelocationSource.audioFolders),
            try Self.readAttribute(Self.readyAttribute, from: ready) == seal
        else { throw StoreError.invalidPath }
        if let wrapper = try directory("pending", in: root) {
            guard Identity(try Self.status(wrapper)) == claim.wrapper, try Self.names(wrapper).isEmpty,
                try Self.readAttribute(Self.attribute, from: wrapper) == claim
            else { throw StoreError.invalidPath }
        }
    }

    private struct SealedFile: Encodable {
        let parent: Identity
        let name: String
        let generation: ShippingRelocationSource.FileGeneration
        let digest: Data
    }

    private struct VerifiedSnapshot: Encodable {
        let claim: Claim
        let sourceGeneration: Data
        let files: [SealedFile]
    }

    private func sealMessage(
        from source: ShippingRelocationSource, payload: FileHandle, at location: URL, claim: Claim
    ) throws -> Data {
        try source.validateSnapshotInputs()
        let expectedFolders = ShippingRelocationSource.audioFolders.filter { !source.audioFiles(in: $0).isEmpty }
        guard Set(expectedFolders) == Set(claim.audio.keys) else { throw StoreError.invalidPath }
        var expectedRoots = Set(expectedFolders + ["halo.db"])
        if source.files.contains("recovery.bin") { expectedRoots.insert("recovery.bin") }
        guard Set(try Self.names(payload)) == expectedRoots else { throw StoreError.invalidPath }
        try ShippingDatabaseSnapshot.verifyBackupExclusion(location, expected: false)
        for file in expectedRoots.subtracting(expectedFolders) {
            try ShippingDatabaseSnapshot.verifyBackupExclusion(location.appending(path: file), expected: false)
        }
        for folder in expectedFolders {
            guard let child = try directory(folder, in: payload),
                try Self.names(child).sorted() == source.audioFiles(in: folder)
            else { throw StoreError.invalidPath }
            try ShippingDatabaseSnapshot.verifyBackupExclusion(location.appending(path: folder))
        }
        let entries = try inventory(payload, claim: claim, requireAllFolders: true)
        let leaves = entries.filter { !$0.isDirectory }
        let files = try leaves.map { entry -> SealedFile in
            guard let generation = entry.fileGeneration else { throw StoreError.invalidPath }
            let file = try entry.openFile()
            var hash = SHA256()
            while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
            guard ShippingRelocationSource.FileGeneration(try Self.status(file)) == generation else {
                throw StoreError.invalidPath
            }
            return SealedFile(
                parent: Identity(try Self.status(entry.parent)), name: entry.name, generation: generation,
                digest: Data(hash.finalize()))
        }
        let current = try inventory(payload, claim: claim, requireAllFolders: true)
        guard entries.elementsEqual(current, by: { $0.name == $1.name && $0.identity == $1.identity }) else {
            throw StoreError.invalidPath
        }
        for entry in leaves { try entry.validate() }
        try source.validateSnapshotInputs()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sourceDigest = SHA256.hash(data: try encoder.encode(source.snapshotGeneration()))
        return try encoder.encode(VerifiedSnapshot(claim: claim, sourceGeneration: Data(sourceDigest), files: files))
    }
}

extension ShippingStagingWorkspace {
    enum PlacementStep: Equatable {
        case syncFile, syncDirectory, syncPayload, willPlace, placed, syncOldParent, syncDestinationParent, syncDevice
    }

    static let finalName = "HaloData.noindex"
    private static let placementAttribute = "io.github.camkeith.halo.precommit-placement-v1"

    private struct Pair {
        let database: Data
        let audio: Data
        var secret: Data?

        init(_ installed: ShippingKeyPairAuthority.Pair, secret: Data?) {
            self.database = installed.database
            self.audio = installed.audio
            self.secret = secret
        }

        init(reading keys: any KeyStore) async throws {
            let installed = try await keys.libraryKeys()
            guard let database = installed.database, database.count == 32,
                let audio = installed.audio, audio.count == 32
            else { throw StoreError.wrongKey }
            self.database = database
            self.audio = audio
        }
    }

    private static func leaseDestination(_ destination: URL) throws -> ShippingLibraryLease {
        guard destination.isFileURL, destination.lastPathComponent == "relocation-destination" else {
            throw StoreError.invalidPath
        }
        let lease = try ShippingLibraryLease.open(at: destination)
        let info = try status(lease.library)
        try checkPrivate(info, directory: true, device: info.st_dev)
        return lease
    }

    /// Only a preexisting synthetic destination participates. Placement never opens a writer or activates a layout.
    static func placeVerified(
        from source: ShippingRelocationSource, in destination: URL, keys: any KeyStore,
        sync: (Int32, PlacementStep) -> Int32 = syncForPlacement,
        checkpoint: (PlacementStep) throws -> Void = { _ in }
    ) async throws -> URL {
        let lease = try leaseDestination(destination)
        defer { withExtendedLifetime(lease) {} }
        var pair = try await Pair(reading: keys)
        pair.secret = try await keys.recoverySecret()
        return try verifiedPlacement(
            from: source, in: destination, parent: lease.library, pair: pair, activation: false,
            sync: sync, checkpoint: checkpoint
        ) { _, database, _ in database }
    }

    private static func verifiedPlacement(
        from source: ShippingRelocationSource, in destination: URL, parent: FileHandle, pair: Pair, activation: Bool,
        sync: (Int32, PlacementStep) -> Int32, checkpoint: (PlacementStep) throws -> Void,
        finish: (FileHandle, URL, () throws -> Void) throws -> URL
    ) throws -> URL {
        let parentID = Identity(try status(parent))
        try checkAncestry(source.libraryDirectory, excluding: parentID, rejectLibrary: false)
        try checkAncestry(parent, excluding: Identity(try status(source.libraryDirectory)), rejectLibrary: true)
        return try withWorkspace(from: source, in: destination.appending(path: "relocation-workspace")) { instance in
            try instance.place(
                from: source, in: destination, parent: parent, parentID: parentID, pair: pair,
                activation: activation, sync: sync, checkpoint: checkpoint, finish: finish)
        }
    }

    static func syncForPlacement(_ fd: Int32, _ step: PlacementStep) -> Int32 {
        if step == .syncFile || step == .syncDevice { return fcntl(fd, F_FULLFSYNC) }
        return fsync(fd)
    }

    private func place(
        from source: ShippingRelocationSource, in destination: URL, parent: FileHandle, parentID: Identity,
        pair: Pair, activation: Bool, sync: (Int32, PlacementStep) -> Int32, checkpoint: (PlacementStep) throws -> Void,
        finish: (FileHandle, URL, () throws -> Void) throws -> URL
    ) throws -> URL {
        func validateParent(finalExists: Bool?, publishing: Bool = false) throws {
            var info = stat()
            var names = Set(try Self.names(parent))
            if activation {
                for name in names where ShippingActivationReceipt.isTemporary(name) {
                    try ShippingActivationReceipt.checkTemporary(name, in: parent)
                    names.remove(name)
                }
                if publishing { names.remove(ShippingActivationReceipt.name) }
            }
            guard fstatat(AT_FDCWD, destination.path, &info, AT_SYMLINK_NOFOLLOW) == 0, Identity(info) == parentID,
                workspaceID.device == parentID.device,
                try Self.named("relocation-workspace", in: parent).map(Identity.init) == workspaceID,
                names.subtracting([Self.finalName]) == ["relocation-workspace"],
                finalExists == nil || finalExists == names.contains(Self.finalName)
            else { throw StoreError.invalidPath }
            try Self.checkPrivate(info, directory: true, device: parentID.device)
        }
        func barrier(_ step: PlacementStep, _ file: FileHandle) throws {
            try checkpoint(step)
            guard sync(file.fileDescriptor, step) == 0 else { throw StoreError.fileSystem }
        }
        let finalExists = try Self.named(Self.finalName, in: parent) != nil
        try validateParent(finalExists: finalExists)
        let currentParent = finalExists ? parent : root
        let name = finalExists ? Self.finalName : "ready"
        let final = destination.appending(path: Self.finalName)
        let location = finalExists ? final : url.appending(path: "ready")
        guard let payload = try directory(name, in: currentParent) else { throw StoreError.invalidPath }
        let lease = try ShippingLibraryLease(payload)
        defer { withExtendedLifetime(lease) {} }
        let seal = try authenticate(
            payload, at: location, named: name, in: currentParent, from: source, key: pair.database)
        let entries = try inventory(payload, claim: seal.claim, requireAllFolders: true)
        try Self.verifyPair(pair, entries: entries, at: location)
        // The authenticated ready evidence survives relocation. Bind the intended parent before the namespace changes.
        let binding = try Self.placementBinding(seal, parentID: parentID, key: pair.database)
        if fgetxattr(payload.fileDescriptor, Self.placementAttribute, nil, 0, 0, 0) < 0 {
            guard errno == ENOATTR, !finalExists else { throw StoreError.invalidPath }
            try Self.writeAttribute(Self.placementAttribute, value: binding, to: payload)
        }
        guard try Self.readAttribute(Self.placementAttribute, from: payload) == binding else {
            throw StoreError.invalidPath
        }
        for entry in entries where !entry.isDirectory { try barrier(.syncFile, entry.openFile()) }
        for entry in entries where entry.isDirectory {
            guard let child = try directory(entry.name, in: entry.parent),
                Identity(try Self.status(child)) == entry.identity
            else { throw StoreError.invalidPath }
            try barrier(.syncDirectory, child)
        }
        try barrier(.syncPayload, payload)
        if !finalExists {
            try checkpoint(.willPlace)
            // A competing final name is resolved atomically by RENAME_EXCL. Every other entry must still match.
            try validateParent(finalExists: nil)
            _ = try authenticate(
                payload, at: location, named: name, in: currentParent, from: source, key: pair.database)
            guard try Self.readAttribute(Self.placementAttribute, from: payload) == binding else {
                throw StoreError.invalidPath
            }
            try Self.move("ready", from: root, to: Self.finalName, in: parent)
            try checkpoint(.placed)
        }
        // A retry repeats every barrier, including both directories affected by the cross-directory rename.
        try barrier(.syncOldParent, root)
        try barrier(.syncDestinationParent, parent)
        guard let database = entries.first(where: { $0.name == "halo.db" }) else { throw StoreError.invalidPath }
        try barrier(.syncDevice, database.openFile())
        func revalidate(publishing: Bool) throws {
            try validateParent(finalExists: true, publishing: publishing)
            _ = try authenticate(
                payload, at: final, named: Self.finalName, in: parent, from: source, key: pair.database)
            guard try Self.readAttribute(Self.placementAttribute, from: payload) == binding else {
                throw StoreError.invalidPath
            }
        }
        try revalidate(publishing: false)
        return try finish(payload, final.appending(path: "halo.db")) { try revalidate(publishing: activation) }
    }

    private static func placementBinding(_ seal: ReadySeal, parentID: Identity, key: Data) throws -> Data {
        struct Placement: Encodable {
            let ready: Data
            let parent: Identity
            let name: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let message = try encoder.encode(Placement(ready: seal.signature, parent: parentID, name: finalName))
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: signingKey(key, purpose: placementAttribute)))
    }

    private static func verifyPair(_ pair: Pair, entries: [Entry], at location: URL) throws {
        var audioVerified = false
        var pendingFailure: StoreError?
        var envelope: Data?
        if let entry = entries.first(where: { $0.name == "recovery.bin" }) {
            let file = try entry.openFile()
            // Version, GCM nonce/tag and two 32-byte keys make the recovery envelope small.
            guard let size = entry.fileGeneration?.size, (1...4096).contains(size),
                let bytes = try file.read(upToCount: Int(size)), bytes.count == Int(size)
            else { throw StoreError.wrongRecoverySecret }
            envelope = bytes
            if let secret = pair.secret {
                do {
                    let recovered = try RecoverySecret.open(envelope: bytes, secret: secret)
                    guard recovered.database == pair.database, recovered.audio == pair.audio else {
                        throw StoreError.wrongKey
                    }
                    audioVerified = true
                } catch let error as StoreError {
                    pendingFailure = error
                }
            }
        }
        var configuration = Configuration()
        configuration.readonly = true
        configuration.prepareDatabase { db in
            try LocalStore.prepareCipher(db, key: pair.database)
            try db.execute(sql: "PRAGMA query_only = ON")
        }
        let queue = try DatabaseQueue(path: location.appending(path: "halo.db").path, configuration: configuration)
        try queue.read { db in
            guard try Int.fetchOne(db, sql: "PRAGMA query_only") == 1,
                try db.tableExists("grdb_migrations"), try String.fetchOne(db, sql: "PRAGMA journal_mode") == "delete"
            else { throw StoreError.cipherMismatch }
            if let envelope, try VaultRecoveryConfirmation.verifies(in: db, envelope: envelope, audioKey: pair.audio) {
                audioVerified = true
            } else if let pendingFailure {
                throw pendingFailure
            }
            for entry in entries where ShippingRelocationSource.isAudioFile(entry.name) {
                let id = String(entry.name.dropLast(".haloaudio".count))
                guard let uuid = UUID(uuidString: id),
                    let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT r.wrapped_file_key,
                              COALESCE(d.state = 'recording', 0) OR (r.subject_kind = 'meeting' AND r.frame_count = 0)
                                AS interrupted
                            FROM recording r LEFT JOIN dictation d ON r.subject_kind = 'dictation' AND d.id = r.subject_id
                            WHERE r.id = ?
                            """, arguments: [id]),
                    let wrapped: Data = row["wrapped_file_key"]
                else { throw StoreError.invalidAudio }
                var key = try LocalStore.unwrap(wrapped, audioKey: pair.audio)
                defer { key.resetBytes(in: key.startIndex..<key.endIndex) }
                guard key.count == 32 else { throw StoreError.invalidAudio }
                let verified = try AudioFile.authenticatesFirstFrame(
                    entry.openFile(), id: uuid, fileKey: SymmetricKey(data: key), interrupted: row["interrupted"])
                audioVerified = verified || audioVerified
            }
        }
        try queue.close()
        guard audioVerified else { throw StoreError.wrongKey }
    }
}

extension ShippingStagingWorkspace {
    typealias ActivationStep = ShippingActivationReceipt.Step

    static func activate(
        in destination: URL, access: ShippingKeyPairAuthority.Access, recoverySecret: () async throws -> Data?,
        source: () throws -> ShippingRelocationSource,
        mount: (FileHandle) throws -> ShippingActivationReceipt.Mount = ShippingActivationReceipt.Mount.observe,
        sync: (Int32, ActivationStep) -> Int32 = ShippingActivationReceipt.sync,
        checkpoint: (ActivationStep) throws -> Void = { _ in }
    ) async throws -> URL {
        let lease = try leaseDestination(destination)
        defer { withExtendedLifetime(lease) {} }
        return try await access.withPair { installed in
            let receipt = try ShippingActivationReceipt(
                parent: lease.library, destination: destination, pair: installed,
                mount: mount(lease.library))
            if let selected = try receipt.committed(sync: sync, checkpoint: checkpoint) {
                return selected.databaseURL
            }
            let original = try source()
            let pair = Pair(installed, secret: try await recoverySecret())
            return try verifiedPlacement(
                from: original, in: destination, parent: lease.library, pair: pair, activation: true,
                sync: syncForPlacement, checkpoint: { _ in },
                finish: { library, _, revalidate in
                    try receipt.publish(library: library, revalidate: revalidate, sync: sync, checkpoint: checkpoint)
                })
        }
    }

    /// Opens only an already committed synthetic destination. There is no source or recovery-secret provider.
    static func openCommittedStore(
        in destination: URL, access: ShippingKeyPairAuthority.Access,
        checkpoint: (ActivationStep) throws -> Void = { _ in }
    ) async throws -> LocalStore {
        try await access.withPair { installed in
            let lease = try leaseDestination(destination)
            defer { withExtendedLifetime(lease) {} }
            let receipt = try ShippingActivationReceipt(
                parent: lease.library, destination: destination, pair: installed,
                mount: ShippingActivationReceipt.Mount.observe(lease.library))
            guard let library = try receipt.committed(sync: ShippingActivationReceipt.sync, checkpoint: checkpoint)
            else { throw StoreError.invalidPath }
            return try await LocalStore.openCommitted(library)
        }
    }

    static func openPrivateFile(_ name: String, in parent: FileHandle, device: dev_t) throws -> FileHandle {
        guard let info = try named(name, in: parent) else { throw StoreError.invalidPath }
        try checkPrivate(info, directory: false, device: device)
        return try Entry(
            parent: parent, name: name, identity: Identity(info), isDirectory: false,
            fileGeneration: ShippingRelocationSource.FileGeneration(info)
        ).openFile()
    }
}
