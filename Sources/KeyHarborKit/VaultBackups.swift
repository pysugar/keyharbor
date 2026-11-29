import CryptoKit
import Darwin
import Foundation

public struct VaultBackup: Identifiable, Sendable {
    public enum Status: Sendable { case confirmed, interrupted, legacy, external }

    public let file: URL
    public let vaultName: String
    public let capturedAt: Date
    public let size: Int
    public let status: Status
    public var id: URL { file }
    let checksum: String?

    static let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

    public static func external(_ url: URL) throws -> VaultBackup {
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        return try describe(file, vaultName: file.deletingPathExtension().lastPathComponent, status: .external)
    }

    static func describe(_ file: URL, vaultName: String, status: Status, checksum: String? = nil) throws -> VaultBackup {
        let info = try file.resourceValues(forKeys: fileKeys)
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let date = info.contentModificationDate, let size = info.fileSize else { throw VaultError.damagedBackup }
        return VaultBackup(file: file, vaultName: vaultName, capturedAt: date, size: size, status: status, checksum: checksum)
    }
}

public struct VaultBackups: Sendable {
    public static let retainedVersions = 10
    let directory: URL

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "KeyHarbor/Backups", directoryHint: .isDirectory)) {
        self.directory = directory.standardizedFileURL
    }

    static func checksum(_ bytes: Data) -> String { hex(SHA256.hash(data: bytes)) }

    static func checksum(at file: URL) throws -> String {
        let info = try file.resourceValues(forKeys: VaultBackup.fileKeys)
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw VaultError.damaged }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        return hex(hash.finalize())
    }

    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    private static func identity(_ source: URL) -> String {
        checksum(Data(source.standardizedFileURL.resolvingSymlinksInPath().path.utf8))
    }

    private func historyFolder(for source: URL, rootID: UUID) -> URL {
        let lineage = Self.checksum(Data(rootID.uuidString.utf8))
        return directory.appendingPathComponent(Self.identity(source) + "-" + lineage, isDirectory: true)
    }

    func hasMatchingSnapshot(for source: URL, rootID: UUID, digest: String) -> Bool {
        if History(folder: historyFolder(for: source, rootID: rootID)).matchesConfirmed(digest) { return true }
        let legacyRoot = rootID.legacyReversedBytes
        if legacyRoot != rootID,
           History(folder: historyFolder(for: source, rootID: legacyRoot)).matchesConfirmed(digest) { return true }
        let legacy = directory.appendingPathComponent(Self.identity(source)).appendingPathExtension("kdbx")
        return (try? Self.checksum(at: legacy)) == digest
    }

    static func isChecksum(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func contains(_ file: URL) -> Bool {
        let root = directory.resolvingSymlinksInPath().pathComponents
        return file.standardizedFileURL.resolvingSymlinksInPath().pathComponents.starts(with: root)
    }

    public func versions(for source: URL? = nil) throws -> [VaultBackup] {
        let selectedID = source.map(Self.identity)
        let candidates = try list(directory, keys: [.isDirectoryKey, .isSymbolicLinkKey])
        let sourceName = source?.deletingPathExtension().lastPathComponent
        var versions: [VaultBackup] = []
        for item in candidates {
            let filename = item.lastPathComponent
            let lineage = filename.components(separatedBy: "-")
            if lineage.count == 2, lineage.allSatisfy(Self.isChecksum), selectedID == nil || selectedID == lineage[0] {
                let info = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if info?.isDirectory == true && info?.isSymbolicLink != true {
                    let name = sourceName ?? History.name(in: item) ?? "密码库 \(lineage[0].prefix(8))"
                    if let snapshots = try? History(folder: item).versions(name: name) { versions += snapshots }
                }
            } else if item.pathExtension == "kdbx" {
                let legacyID = item.deletingPathExtension().lastPathComponent
                guard Self.isChecksum(legacyID), selectedID == nil || selectedID == legacyID else { continue }
                let name = sourceName ?? "密码库 \(legacyID.prefix(8))"
                if let version = try? VaultBackup.describe(item, vaultName: name, status: .legacy) { versions.append(version) }
            }
        }
        return Self.newestFirst(versions)
    }

    private static func newestFirst(_ versions: [VaultBackup]) -> [VaultBackup] {
        versions.sorted {
            if $0.capturedAt != $1.capturedAt { return $0.capturedAt > $1.capturedAt }
            return $0.file.path < $1.file.path
        }
    }

    private func list(_ folder: URL, keys: [URLResourceKey]) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private static func ensureDirectory(_ url: URL) throws {
        let fs = FileManager.default
        do {
            let existed = fs.fileExists(atPath: url.path)
            try fs.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard isRealDirectory(url) else { throw VaultError.backupFailed }
            if !existed { try AtomicVaultFile.synchronizeDirectory(url.deletingLastPathComponent()) }
        } catch {
            throw VaultError.backupFailed
        }
    }

    private static func lockDirectory(_ folder: URL) throws -> Int32 {
        // The lock survives snapshot replacement and serializes rotations across app processes.
        let lock = folder.appendingPathComponent(".lock")
        let fd = Darwin.open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600 as mode_t)
        guard fd >= 0 else { throw VaultError.backupFailed }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            _ = Darwin.close(fd)
            throw VaultError.backupFailed
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR {
                _ = Darwin.close(fd)
                throw VaultError.backupFailed
            }
        }
        return fd
    }

    private static func mergeLegacyHistory(from legacyFolder: URL, into folder: URL) throws {
        let fs = FileManager.default
        let files = try fs.contentsOfDirectory(at: legacyFolder, includingPropertiesForKeys: Array(VaultBackup.fileKeys),
                                               options: [.skipsHiddenFiles])
        for file in files {
            let digest = file.deletingPathExtension().lastPathComponent
            guard isChecksum(digest) else { continue }
            switch file.pathExtension {
            case "kdbx":
                guard (try? checksum(at: file)) == digest else { continue }
                let destination = folder.appendingPathComponent(file.lastPathComponent)
                if (try? checksum(at: destination)) == digest {
                    try fs.removeItem(at: file)
                } else {
                    guard rename(file.path, destination.path) == 0 else { throw VaultError.backupFailed }
                }
            case "pending-kdbx":
                guard (try? checksum(at: file)) == digest else { continue }
                let finalDestination = folder.appendingPathComponent(digest).appendingPathExtension("kdbx")
                let pendingDestination = folder.appendingPathComponent(file.lastPathComponent)
                if (try? checksum(at: finalDestination)) == digest || (try? checksum(at: pendingDestination)) == digest {
                    try fs.removeItem(at: file)
                } else {
                    guard rename(file.path, pendingDestination.path) == 0 else { throw VaultError.backupFailed }
                }
            default:
                continue
            }
        }
        let targetLabel = folder.appendingPathComponent(".name")
        if !fs.fileExists(atPath: targetLabel.path), let legacyName = History.name(in: legacyFolder) {
            do {
                try AtomicVaultFile.install(Data(legacyName.utf8), at: targetLabel, createOnly: true)
            } catch VaultError.alreadyExists {
            } catch {
                throw VaultError.backupFailed
            }
        }
        try AtomicVaultFile.synchronizeDirectory(folder)
    }

    func withHistory<T>(for source: URL, rootID: UUID, _ operation: (History) throws -> T) throws -> T {
        let fs = FileManager.default
        try Self.ensureDirectory(directory)
        let folder = historyFolder(for: source, rootID: rootID)
        let legacyRoot = rootID.legacyReversedBytes
        let legacyFolder = legacyRoot != rootID ? historyFolder(for: source, rootID: legacyRoot) : nil

        // Fast path: rename the pre-RFC-4122 lineage directory before creating or locking the canonical folder.
        var migrated = false
        if let legacyFolder, Self.isRealDirectory(legacyFolder), !fs.fileExists(atPath: folder.path) {
            do {
                let legacyFD = try Self.lockDirectory(legacyFolder)
                defer { _ = Darwin.close(legacyFD) }
                if Self.isRealDirectory(legacyFolder), !fs.fileExists(atPath: folder.path) {
                    if rename(legacyFolder.path, folder.path) == 0 {
                        migrated = true
                        try AtomicVaultFile.synchronizeDirectory(directory)
                    } else if errno != EEXIST && errno != ENOTEMPTY && errno != ENOENT {
                        throw VaultError.backupFailed
                    }
                }
            } catch let error as VaultError {
                throw error
            } catch {
                throw VaultError.backupFailed
            }
        }

        try Self.ensureDirectory(folder)
        let fd = try Self.lockDirectory(folder)
        defer { _ = Darwin.close(fd) }

        // Fallback merge if both folders existed (strict lock order: canonical folder -> legacy folder).
        if !migrated, let legacyFolder, Self.isRealDirectory(legacyFolder) {
            do {
                let legacyFD = try Self.lockDirectory(legacyFolder)
                var legacyOpen = true
                defer { if legacyOpen { _ = Darwin.close(legacyFD) } }
                if Self.isRealDirectory(legacyFolder) {
                    try Self.mergeLegacyHistory(from: legacyFolder, into: folder)
                    let remaining = try fs.contentsOfDirectory(at: legacyFolder, includingPropertiesForKeys: nil,
                                                               options: [.skipsHiddenFiles])
                    if remaining.isEmpty {
                        _ = Darwin.close(legacyFD)
                        legacyOpen = false
                        try? fs.removeItem(at: legacyFolder.appendingPathComponent(".name"))
                        try? fs.removeItem(at: legacyFolder.appendingPathComponent(".lock"))
                        _ = rmdir(legacyFolder.path)
                        try AtomicVaultFile.synchronizeDirectory(directory)
                    }
                }
            } catch let error as VaultError {
                throw error
            } catch {
                throw VaultError.backupFailed
            }
        }

        let label = folder.appendingPathComponent(".name")
        if !fs.fileExists(atPath: label.path) {
            try? AtomicVaultFile.install(Data(source.deletingPathExtension().lastPathComponent.utf8), at: label, createOnly: true)
        }
        return try operation(History(folder: folder))
    }

    struct History {
        let folder: URL

        static func name(in folder: URL) -> String? {
            let label = folder.appendingPathComponent(".name")
            guard let info = try? label.resourceValues(forKeys: VaultBackup.fileKeys),
                  info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size > 0, size <= 1024
            else { return nil }
            return try? String(contentsOf: label, encoding: .utf8)
        }

        private func path(_ digest: String, pending: Bool = false) -> URL {
            folder.appendingPathComponent(digest).appendingPathExtension(pending ? "pending-kdbx" : "kdbx")
        }

        func matchesConfirmed(_ digest: String) -> Bool { (try? checksum(at: path(digest))) == digest }

        func versions(name: String = "") throws -> [VaultBackup] {
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(VaultBackup.fileKeys),
                                                                     options: [.skipsHiddenFiles])
            let snapshots = files.compactMap { file -> VaultBackup? in
                let digest = file.deletingPathExtension().lastPathComponent
                guard isChecksum(digest) else { return nil }
                let status: VaultBackup.Status
                switch file.pathExtension {
                case "kdbx": status = .confirmed
                case "pending-kdbx": status = .interrupted
                default: return nil
                }
                return try? VaultBackup.describe(file, vaultName: name, status: status, checksum: digest)
            }
            return newestFirst(snapshots)
        }

        // A verified pending snapshot can be published without writing a second copy.
        @discardableResult func record(_ bytes: Data, digest: String) throws -> Bool {
            if matchesConfirmed(digest) { return false }
            let wroteSnapshot = try prepare(bytes, digest: digest)
            try publish(digest)
            return wroteSnapshot
        }

        // The pending bytes are already authenticated; publication happens after the main file is read back.
        @discardableResult func prepare(_ bytes: Data, digest: String) throws -> Bool {
            let pending = path(digest, pending: true)
            let needsWrite = (try? checksum(at: pending)) != digest
            if needsWrite {
                try AtomicVaultFile.install(bytes, at: pending, createOnly: false)
                guard try checksum(at: pending) == digest else { throw VaultError.backupFailed }
            }
            try AtomicVaultFile.synchronizeDirectory(folder)
            return needsWrite
        }

        func publish(_ digest: String) throws {
            let pending = path(digest, pending: true)
            let final = path(digest)
            if (try? checksum(at: final)) == digest {
                try AtomicVaultFile.synchronizeDirectory(folder)
                try? FileManager.default.removeItem(at: pending)
                return
            }
            guard rename(pending.path, final.path) == 0, try checksum(at: final) == digest else { throw VaultError.backupFailed }
            try AtomicVaultFile.synchronizeDirectory(folder)
        }

        func discardPending(_ digest: String) { try? FileManager.default.removeItem(at: path(digest, pending: true)) }

        func trim(current: String, previous: String?) {
            guard let versions = try? versions() else { return }
            let confirmed = versions.filter { $0.status == .confirmed }
            guard confirmed.count > retainedVersions,
                  (try? checksum(at: path(current))) == current,
                  previous.map({ (try? checksum(at: path($0))) == $0 }) ?? false else { return }
            var keep = Set([current, previous].compactMap { $0 })
            for backup in confirmed {
                guard let digest = backup.checksum else { continue }
                if keep.contains(digest) { continue }
                if keep.count < retainedVersions { keep.insert(digest) }
                else { try? FileManager.default.removeItem(at: backup.file) }
            }
        }
    }
}
