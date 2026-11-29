import Darwin
import Foundation
import KDBXKit
import LocalAuthentication

public actor VaultSession {
    private let url: URL
    private let key: UnlockData
    public nonisolated let supportsTouchID: Bool
    private let backups: VaultBackups
    private var content: KDBXContent
    private var digest: String
    private var index: VaultIndex
    public private(set) var backupNeedsAttention: Bool

    private init(url: URL, key: UnlockData, supportsTouchID: Bool, backups: VaultBackups, content: KDBXContent,
                 digest: String, isBackup: Bool, backupNeedsAttention: Bool) {
        self.url = url
        self.key = key
        self.supportsTouchID = supportsTouchID && !isBackup
        self.content = content
        self.backups = backups
        self.digest = digest
        self.backupNeedsAttention = backupNeedsAttention
        index = content.index(fallbackName: url.deletingPathExtension().lastPathComponent, isBackup: isBackup)
    }

    public static func open(_ file: URL, password: String?, keyFile: URL? = nil, backups: URL? = nil) throws -> VaultSession {
        let key = try credential(password, keyFile)
        return try open(file, key: key, supportsTouchID: keyFile == nil && password?.isEmpty == false,
                        backups: backupStore(backups))
    }

    static func matchesRootID(_ actual: UUID, expected: UUID) -> Bool {
        actual == expected || actual.legacyReversedBytes == expected
    }

    static func open(_ file: URL, key: UnlockData, supportsTouchID: Bool, backups: VaultBackups,
                     expectedRoot: UUID? = nil) throws -> VaultSession {
        let url = file.standardizedFileURL.resolvingSymlinksInPath()
        let bytes = try readCoordinated(url)
        let content = try decode(bytes, key: key)
        if let expectedRoot, !Self.matchesRootID(content.database.root.group.uuid, expected: expectedRoot) {
            throw TouchIDStore.Failure.invalidRecord
        }
        return finishOpening(url, key: key, supportsTouchID: supportsTouchID, backups: backups, content: content, bytes: bytes)
    }

    private static func decode(_ bytes: Data, key: UnlockData) throws -> KDBXContent {
        do { return try KDBXReader.parse(bytes, unlockData: key) }
        catch {
            switch error {
            case .wrongCredentials: throw VaultError.wrongCredentials
            case .decompressedPayloadTooLarge: throw VaultError.oversized
            case .unsupportedEncryption, .unsupportedFormatVersion, .unsupportedCompression, .unsupportedKDF, .kdfParametersOutOfRange, .invalidFileSignature:
                throw VaultError.unsupported
            default: throw VaultError.damaged
            }
        }
    }

    private static func backupStore(_ directory: URL?) -> VaultBackups {
        directory.map(VaultBackups.init(directory:)) ?? VaultBackups()
    }

    private static func finishOpening(_ url: URL, key: UnlockData, supportsTouchID: Bool, backups: VaultBackups,
                                      content: KDBXContent, bytes: Data) -> VaultSession {
        let digest = VaultBackups.checksum(bytes)
        let isBackup = backups.contains(url)
        let rootID = content.database.root.group.uuid
        var warning = false
        if !isBackup && !backups.hasMatchingSnapshot(for: url, rootID: rootID, digest: digest) {
            do {
                try backups.withHistory(for: url, rootID: rootID) { history in
                    guard (try? VaultBackups.checksum(at: url)) == digest else { throw VaultError.changed }
                    guard try history.record(bytes, digest: digest) else { return }
                    // Only rotate after the authenticated bytes still match the committed file.
                    guard (try? VaultBackups.checksum(at: url)) == digest else { throw VaultError.changed }
                    let previous = try history.versions().first { $0.status == .confirmed && $0.checksum != digest }?.checksum
                    try AtomicVaultFile.synchronizeDirectory(url.deletingLastPathComponent())
                    history.trim(current: digest, previous: previous)
                }
            } catch { warning = true }
        }
        return VaultSession(url: url, key: key, supportsTouchID: supportsTouchID, backups: backups, content: content,
                            digest: digest, isBackup: isBackup, backupNeedsAttention: warning)
    }

    private static func readCoordinated(_ url: URL) throws -> Data {
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { file in
            result = Result {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw VaultError.unsupported }
                return try Data(contentsOf: file)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw VaultError.damaged }
        return try result.get()
    }

    public func touchIDRecord() throws -> Data {
        guard supportsTouchID else { throw TouchIDStore.Failure.requiresPasswordOnly }
        return try TouchIDStore.seal(key, file: url, rootID: index.rootID)
    }

    @MainActor public static func openWithTouchID(_ file: URL, store: TouchIDStore, context: LAContext,
                                                backups: URL? = nil) async throws -> VaultSession {
        let credential = try await store.recover(file, context: context)
        do {
            let session = try await Task.detached(priority: .userInitiated) {
                try open(file, key: credential.key, supportsTouchID: true, backups: backupStore(backups), expectedRoot: credential.id)
            }.value
            let actualRoot = await session.snapshot().rootID
            if credential.id != actualRoot, credential.id == actualRoot.legacyReversedBytes {
                // Best-effort upgrade of a legacy byte-reversed Touch ID record to the canonical RFC 4122 root UUID.
                if let upgraded = try? await session.touchIDRecord() {
                    try? store.install(upgraded, for: file)
                }
            }
            return session
        }
        catch VaultError.wrongCredentials { throw TouchIDStore.Failure.invalidRecord }
    }

    public static func create(_ file: URL, password: String?, keyFile: URL? = nil, backups: URL? = nil) throws -> VaultSession {
        guard keyFile != nil || password?.isEmpty == false else { throw VaultError.invalidKey }
        let url = file.standardizedFileURL
        let key = try credential(password, keyFile)
        let store = backupStore(backups)
        let content = KDBXContent.makeEmpty(databaseName: url.deletingPathExtension().lastPathComponent, generator: "KeyHarbor")
        let bytes = try encode(content, key: key)
        let verified = try decode(bytes, key: key)
        return try installNewVault(bytes, at: url, key: key, supportsTouchID: keyFile == nil && password?.isEmpty == false,
                                  backups: store, content: verified)
    }

    public static func restore(_ backup: VaultBackup, to destination: URL, password: String?, keyFile: URL? = nil,
                               backups: URL? = nil) throws -> VaultSession {
        let store = backupStore(backups)
        let url = destination.standardizedFileURL
        let bytes = try readCoordinated(backup.file)
        if let checksum = backup.checksum, VaultBackups.checksum(bytes) != checksum { throw VaultError.damagedBackup }
        let key = try credential(password, keyFile)
        let verified = try decode(bytes, key: key)
        return try installNewVault(bytes, at: url, key: key, supportsTouchID: keyFile == nil && password?.isEmpty == false,
                                  backups: store, content: verified)
    }

    private static func installNewVault(_ bytes: Data, at url: URL, key: UnlockData, supportsTouchID: Bool,
                                        backups: VaultBackups, content: KDBXContent) throws -> VaultSession {
        // Resolve the parent even when the requested filename does not yet exist.
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard !backups.contains(parent) else { throw VaultError.readOnly("请选择自动备份目录以外的位置。") }
        let target = parent.appendingPathComponent(url.lastPathComponent)
        try AtomicVaultFile.install(bytes, at: target, createOnly: true)
        guard (try? VaultBackups.checksum(at: target)) == VaultBackups.checksum(bytes) else { throw VaultError.writeFailed }
        return finishOpening(target, key: key, supportsTouchID: supportsTouchID, backups: backups, content: content, bytes: bytes)
    }

    private static func credential(_ password: String?, _ keyFile: URL?) throws -> UnlockData {
        let data = try keyFile.map { try Data(contentsOf: $0) }
        do {
            if let password { return try UnlockData(masterPassword: password, keyFile: data) }
            if let data, !data.isEmpty { return try UnlockData(keyFile: data) }
        } catch { throw VaultError.invalidKey }
        throw VaultError.invalidKey
    }

    private static func encode(_ content: KDBXContent, key: UnlockData) throws -> Data {
        let stream = OutputStream.toMemory()
        stream.open()
        defer { stream.close() }
        do { try KDBXWriter(to: stream).write(content, unlockData: key) }
        catch { throw VaultError.writeFailed }
        guard let bytes = stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data else { throw VaultError.writeFailed }
        return bytes
    }

    public func snapshot() -> VaultIndex { index }

    public func passwordIssues() throws -> [UUID: Set<PasswordIssue>] {
        try content.database.passwordIssues(at: .now)
    }

    public func existingBackup() -> URL? {
        (try? backups.versions(for: url))?.first { $0.status == .confirmed || $0.status == .legacy }?.file
    }

    public func upgradeCopy(to destination: URL) throws -> VaultSession {
        guard index.canUpgrade else { throw VaultError.unsupported }
        let url = destination.standardizedFileURL
        var copy = content
        copy.upgradeToArgon2id()
        let bytes = try Self.encode(copy, key: key)
        let upgraded = try KDBXReader.parse(bytes, unlockData: key)
        guard upgraded.readOnlyReason == nil else { throw VaultError.writeFailed }
        return try Self.installNewVault(bytes, at: url, key: key, supportsTouchID: supportsTouchID, backups: backups, content: upgraded)
    }

    private func entry(_ id: UUID) throws -> (EntryRow, KDBX.Entry) {
        let root = content.database.root.group
        guard let row = index.entries.first(where: { $0.id == id }),
              let path = root.path(to: row.groupID),
              let entry = root[path[...]].entries.first(where: { $0.uuid == id }) else { throw VaultError.missing }
        return (row, entry)
    }

    public func detail(_ id: UUID) throws -> EntryDetail {
        let (row, entry) = try entry(id)
        return Self.summary(row, entry)
    }

    public func history(_ id: UUID) throws -> [EntryDetail] {
        let (row, entry) = try entry(id)
        return entry.history.map { version in
            Self.summary(version.row(in: row.groupID, trashed: row.inTrash, searchable: false), version)
        }
    }

    private static func summary(_ row: EntryRow, _ entry: KDBX.Entry) -> EntryDetail {
        EntryDetail(row: row, fields: entry.strings.map(VaultField.init), attachments: entry.binaries.map(\.key),
                           historyCount: entry.history.count, created: entry.times?.creationTime,
                           expiry: entry.times?.expires == true ? entry.times?.expiryTime : nil)
    }

    public func attachment(_ name: String, entryID: UUID) throws -> Data {
        let (_, entry) = try entry(entryID)
        guard let value = entry.binaries.first(where: { $0.key == name })?.value else { throw VaultError.missing }
        if case .ref(let ref) = value, Int(ref) < content.innerHeader.binaryContent.count {
            return content.innerHeader.binaryContent[Int(ref)].data
        }
        guard let data = value.inlineData else { throw VaultError.damaged }
        return data
    }

    public func commit(_ change: VaultChange) throws -> VaultIndex {
        if let reason = index.readOnlyReason { throw VaultError.readOnly(reason) }
        var candidate = content
        try candidate.apply(change)
        let bytes = try Self.encode(candidate, key: key)
        // Verify the encrypted candidate before replacing the only live database.
        let verified: KDBXContent
        do { verified = try KDBXReader.parse(bytes, unlockData: key) }
        catch KDBXReader.Error.decompressedPayloadTooLarge { throw VaultError.oversized }
        catch { throw VaultError.writeFailed }
        guard verified.readOnlyReason == nil else { throw VaultError.writeFailed }
        let nextDigest = VaultBackups.checksum(bytes)
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<Bool, Error>?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            result = Result {
                try persist(bytes, nextDigest: nextDigest, at: target)
            }
        }
        guard let result else {
            if let coordinationError { throw coordinationError }
            throw VaultError.writeFailed
        }
        backupNeedsAttention = try !result.get()
        content = verified
        digest = nextDigest
        index = content.index(fallbackName: url.deletingPathExtension().lastPathComponent)
        return index
    }

    private func persist(_ bytes: Data, nextDigest: String, at target: URL) throws -> Bool {
        try backups.withHistory(for: url, rootID: index.rootID) { history in
            guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let current = try? Data(contentsOf: target), VaultBackups.checksum(current) == digest else { throw VaultError.changed }
            let created: Bool
            do {
                try history.record(current, digest: digest)
                created = try history.prepare(bytes, digest: nextDigest)
            } catch { throw VaultError.backupFailed }
            do {
                try AtomicVaultFile.install(bytes, at: target, createOnly: false, preserveMetadata: true) {
                    // Noncoordinating writers can change the file while the new bytes are staged.
                    guard (try? VaultBackups.checksum(at: target)) == digest else { throw VaultError.changed }
                }
            } catch {
                if created, (try? VaultBackups.checksum(at: target)) == digest { history.discardPending(nextDigest) }
                throw error
            }
            guard (try? VaultBackups.checksum(at: target)) == nextDigest else { throw VaultError.changed }
            do {
                try history.publish(nextDigest)
                try AtomicVaultFile.synchronizeDirectory(target.deletingLastPathComponent())
            }
            catch { return false }
            history.trim(current: nextDigest, previous: digest)
            return true
        }
    }
}

enum AtomicVaultFile {
    static func synchronizeDirectory(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { _ = Darwin.close(fd) }
        while fsync(fd) != 0 {
            if errno != EINTR { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
    }

    // Stage on the target volume. A create must never replace an existing file, even after a save panel race.
    static func install(_ data: Data, at url: URL, createOnly: Bool, preserveMetadata: Bool = false,
                        beforeReplace: () throws -> Void = {}) throws {
        var template = Array(url.deletingLastPathComponent().appendingPathComponent(".keyharbor.XXXXXX").path.utf8CString)
        let fd = mkstemp(&template)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let staging = URL(fileURLWithFileSystemRepresentation: template, isDirectory: false, relativeTo: nil)
        defer { _ = unlink(staging.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        if createOnly {
            guard renamex_np(staging.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw VaultError.alreadyExists }
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        } else if preserveMetadata {
            try beforeReplace()
            _ = try FileManager.default.replaceItemAt(url, withItemAt: staging)
        } else if rename(staging.path, url.path) != 0 {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }
}
