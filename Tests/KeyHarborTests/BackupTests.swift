import Foundation
import Testing
@testable import KeyHarborKit

@Test func editingEquivalentUnicodePasswordSavesExactBytesAndHistory() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let vault = try fixture.create()
    var draft = EntryDraft(groupID: await vault.snapshot().rootID)
    let previous = "fixture-caf\u{00E9}"
    let changed = "fixture-cafe\u{0301}"
    #expect(previous == changed && !previous.utf8.elementsEqual(changed.utf8))
    draft.title = "Byte comparison"
    draft.password = previous
    _ = try await vault.commit(.add(draft))
    draft.password = changed
    _ = try await vault.commit(.edit(draft))

    let reopened = try fixture.open()
    let saved = try await reopened.detail(draft.id)
    let history = try await reopened.history(draft.id)
    #expect(saved.field("Password")?.reveal().utf8.elementsEqual(changed.utf8) == true)
    #expect(history.last?.field("Password")?.reveal().utf8.elementsEqual(previous.utf8) == true)
}

@Test func authenticatedOpenCreatesOneSnapshotOfAnUneditedImport() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let other = fixture.dir.appendingPathComponent("other-app")
    _ = try VaultSession.create(fixture.file, password: fixture.key, backups: other)
    let initial = try Data(contentsOf: fixture.file)
    let store = VaultBackups(directory: fixture.backups)
    #expect(throws: VaultError.self) { try VaultSession.open(fixture.file, password: "wrong", backups: fixture.backups) }
    #expect(try store.versions(for: fixture.file).isEmpty)

    let first = try fixture.open()
    #expect(await !first.backupNeedsAttention)
    _ = try fixture.open()
    let versions = try store.versions(for: fixture.file)
    #expect(versions.count == 1)
    let version = try #require(versions.first)
    #expect(version.status == .confirmed)
    #expect(try Data(contentsOf: version.file) == initial && Data(contentsOf: fixture.file) == initial)
    let mode = try FileManager.default.attributesOfItem(atPath: version.file.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o600)

    try initial.prefix(32).write(to: version.file)
    _ = try fixture.open()
    #expect(try Data(contentsOf: version.file) == initial)

    let inspection = try VaultSession.open(version.file, password: fixture.key, backups: fixture.backups)
    let index = await inspection.snapshot()
    #expect(index.readOnlyReason != nil && !inspection.supportsTouchID)
    await #expect(throws: VaultError.self) { try await inspection.commit(.add(EntryDraft(groupID: index.rootID))) }
    #expect(try store.versions().count == 1)
}

@Test func reopeningAnIdenticalVaultSkipsRotationEvenWhenHistoryExceedsLimit() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let original = try fixture.create()
    let rootID = await original.snapshot().rootID
    let originalBytes = try Data(contentsOf: fixture.file)
    let store = VaultBackups(directory: fixture.backups)
    let donor = fixture.dir.appendingPathComponent("Unrotated KDBX.kdbx")
    let donorBackups = fixture.dir.appendingPathComponent("donor-backups")
    try FileManager.default.copyItem(at: fixture.file, to: donor)
    let writer = try VaultSession.open(donor, password: fixture.key, backups: donorBackups)
    var draft = EntryDraft(groupID: rootID)
    draft.title = "Unrotated history"
    _ = try await writer.commit(.add(draft))
    for revision in 0..<VaultBackups.retainedVersions {
        draft.notes = "Revision \(revision)"
        _ = try await writer.commit(.edit(draft))
        let bytes = try Data(contentsOf: donor)
        try store.withHistory(for: fixture.file, rootID: rootID) { history in
            _ = try history.record(bytes, digest: VaultBackups.checksum(bytes))
        }
    }
    let before = try store.versions(for: fixture.file)
    #expect(before.count == VaultBackups.retainedVersions + 1)
    let newest = try #require(before.first)
    #expect(newest.checksum != VaultBackups.checksum(originalBytes))
    let lock = newest.file.deletingLastPathComponent().appendingPathComponent(".lock")
    try FileManager.default.removeItem(at: lock)

    let reopened = try fixture.open()
    _ = try fixture.open()

    let after = try store.versions(for: fixture.file)
    #expect(await !reopened.backupNeedsAttention)
    #expect(after.map(\.id) == before.map(\.id))
    #expect(after.map(\.capturedAt) == before.map(\.capturedAt))
    #expect(!FileManager.default.fileExists(atPath: lock.path))
    #expect(try Data(contentsOf: fixture.file) == originalBytes)
}

@Test func rotationRetainsLatestAndPreviousVersions() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let vault = try fixture.create()
    let store = VaultBackups(directory: fixture.backups)
    let initial = try #require(await vault.existingBackup())
    var entry = EntryDraft(groupID: await vault.snapshot().rootID)
    entry.title = "Rotating snapshots"
    _ = try await vault.commit(.add(entry))
    var previous = Data()
    for revision in 0..<(VaultBackups.retainedVersions + 1) {
        previous = try Data(contentsOf: fixture.file)
        entry.notes = "Revision \(revision)"
        _ = try await vault.commit(.edit(entry))
    }
    let actual = try Data(contentsOf: fixture.file)
    let versions = try store.versions(for: fixture.file)
    #expect(versions.count == VaultBackups.retainedVersions)
    #expect(!FileManager.default.fileExists(atPath: initial.path))
    let bytes = try versions.map { try Data(contentsOf: $0.file) }
    #expect(bytes.contains(actual) && bytes.contains(previous))
    _ = try fixture.open()
    #expect(try store.versions(for: fixture.file).map(\.id) == versions.map(\.id))
}

@Test func replacingAFileWithADifferentVaultKeepsItsOriginalHistory() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let original = try fixture.create()
    var old = EntryDraft(groupID: await original.snapshot().rootID)
    old.title = "Earlier vault"
    _ = try await original.commit(.add(old))
    let store = VaultBackups(directory: fixture.backups)
    let earlier = try store.versions(for: fixture.file).map(\.id)
    try FileManager.default.moveItem(at: fixture.file, to: fixture.dir.appendingPathComponent("Moved.kdbx"))

    let replacement = try fixture.create()
    var entry = EntryDraft(groupID: await replacement.snapshot().rootID)
    entry.title = "Different vault"
    _ = try await replacement.commit(.add(entry))
    for revision in 0..<VaultBackups.retainedVersions {
        entry.notes = "Revision \(revision)"
        _ = try await replacement.commit(.edit(entry))
    }
    let remaining = Set(try store.versions(for: fixture.file).map(\.id))
    #expect(remaining.count == VaultBackups.retainedVersions + earlier.count)
    #expect(Set(earlier).isSubset(of: remaining))
}

@Test func primaryWriteFailureKeepsEveryConfirmedSnapshot() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let primary = fixture.dir.appendingPathComponent("primary", isDirectory: true)
    try FileManager.default.createDirectory(at: primary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let file = primary.appendingPathComponent("WriteFailure.kdbx")
    let vault = try VaultSession.create(file, password: fixture.key, backups: fixture.backups)
    var draft = EntryDraft(groupID: await vault.snapshot().rootID)
    draft.title = "Permitted write"
    _ = try await vault.commit(.add(draft))
    let store = VaultBackups(directory: fixture.backups)
    let versions = try store.versions(for: file)
    let before = try versions.map { try Data(contentsOf: $0.file) }
    let original = try Data(contentsOf: file)
    #expect(versions.count == 2)

    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: primary.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: primary.path) }
    draft.notes = "Must not be committed"
    await #expect(throws: (any Error).self) { try await vault.commit(.edit(draft)) }
    #expect(try Data(contentsOf: file) == original)
    let after = try store.versions(for: file)
    #expect(after.map(\.id) == versions.map(\.id))
    #expect(try after.map { try Data(contentsOf: $0.file) } == before)
    #expect(try await vault.detail(draft.id).field("Notes")?.reveal() == "")
}

private func commitIfCurrent(_ draft: EntryDraft, in session: VaultSession) async throws -> Bool {
    do { _ = try await session.commit(.add(draft)); return true }
    catch VaultError.changed { return false }
}

@Test func concurrentSaveKeepsWinnerAndItsPredecessor() async throws {
    for _ in 0..<3 {
        let fixture = try Scratch()
        defer { fixture.clean() }
        let first = try fixture.create()
        let second = try fixture.open()
        let root = await first.snapshot().rootID
        var left = EntryDraft(groupID: root)
        var right = EntryDraft(groupID: root)
        left.title = "Writer A"
        right.title = "Writer B"
        let leftID = left.id
        let rightID = right.id
        let initial = try Data(contentsOf: fixture.file)
        async let a = commitIfCurrent(left, in: first)
        async let b = commitIfCurrent(right, in: second)
        let (leftWon, rightWon) = try await (a, b)
        #expect(leftWon != rightWon)
        let reopened = try fixture.open()
        #expect(await reopened.snapshot().entries.map(\.id) == [leftWon ? leftID : rightID])
        let current = try Data(contentsOf: fixture.file)
        let versions = try VaultBackups(directory: fixture.backups).versions(for: fixture.file)
        let snapshots = try versions.map { try Data(contentsOf: $0.file) }
        #expect(snapshots.count == 2 && snapshots.contains(initial) && snapshots.contains(current))
        #expect(versions.allSatisfy { $0.status == .confirmed })
    }
}

@Test(.enabled(if: cliURL != nil)) func externalSavePreservesBothVersionsAndBlocksTheStaleDraft() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let vault = try fixture.create()
    let original = try Data(contentsOf: fixture.file)
    try cli(["add", "-q", fixture.file.path, "Saved by KeePassXC"], input: [fixture.key])
    let changed = try Data(contentsOf: fixture.file)
    var draft = EntryDraft(groupID: await vault.snapshot().rootID)
    draft.title = "Stale draft"
    #expect(try await !commitIfCurrent(draft, in: vault))
    #expect(try Data(contentsOf: fixture.file) == changed)

    let reopened = try fixture.open()
    #expect(await reopened.snapshot().entries.map(\.title) == ["Saved by KeePassXC"])
    let versions = try VaultBackups(directory: fixture.backups).versions(for: fixture.file)
    let backups = try versions.map { try Data(contentsOf: $0.file) }
    #expect(backups.count == 2 && backups.contains(original) && backups.contains(changed))
}

@Test func damagedLibraryRecoversLatestAndOlderFullKDBXToNewFiles() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let vault = try fixture.create()
    var entry = EntryDraft(groupID: await vault.snapshot().rootID)
    entry.title = "Recovery"
    entry.password = "fixture-before"
    _ = try await vault.commit(.add(entry))
    let previousBytes = try Data(contentsOf: fixture.file)
    entry.password = "fixture-after"
    _ = try await vault.commit(.edit(entry))
    let saved = try Data(contentsOf: fixture.file)
    let damaged = Data(saved.prefix(saved.count / 2))
    try damaged.write(to: fixture.file)
    #expect(throws: VaultError.self) { try fixture.open() }

    let store = VaultBackups(directory: fixture.backups)
    let available = try store.versions()
    let newest = try #require(available.first { $0.checksum == VaultBackups.checksum(saved) })
    let previous = try #require(available.first { $0.checksum == VaultBackups.checksum(previousBytes) })
    let destination = fixture.dir.appendingPathComponent("Recovered.kdbx")
    #expect(throws: VaultError.self) {
        try VaultSession.restore(newest, to: destination, password: "wrong", backups: fixture.backups)
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    #expect(throws: VaultError.self) {
        try VaultSession.restore(newest, to: fixture.file, password: fixture.key, backups: fixture.backups)
    }
    #expect(try Data(contentsOf: fixture.file) == damaged)

    let restored = try VaultSession.restore(newest, to: destination, password: fixture.key, backups: fixture.backups)
    #expect(try Data(contentsOf: destination) == saved)
    #expect(try await restored.detail(entry.id).field("Password")?.reveal() == entry.password)
    if cliURL != nil {
        let result = try cli(["show", "-q", "-a", "Password", destination.path, entry.title], input: [fixture.key])
        #expect(result == Data((entry.password + "\n").utf8))
    }
    let older = fixture.dir.appendingPathComponent("Older.kdbx")
    let recovered = try VaultSession.restore(previous, to: older, password: fixture.key, backups: fixture.backups)
    #expect(try Data(contentsOf: older) == previousBytes)
    #expect(try await recovered.detail(entry.id).field("Password")?.reveal() == "fixture-before")
    #expect(try Data(contentsOf: fixture.file) == damaged)

    try damaged.write(to: newest.file)
    let invalid = fixture.dir.appendingPathComponent("Rejected.kdbx")
    #expect(throws: VaultError.self) {
        try VaultSession.restore(newest, to: invalid, password: fixture.key, backups: fixture.backups)
    }
    #expect(!FileManager.default.fileExists(atPath: invalid.path))
}

@Test func interruptedSnapshotIsConfirmedOnlyAfterAuthenticatingPrimary() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let original = try fixture.create()
    let store = VaultBackups(directory: fixture.backups)
    let donor = fixture.dir.appendingPathComponent("Candidate.kdbx")
    try FileManager.default.copyItem(at: fixture.file, to: donor)
    let writer = try VaultSession.open(donor, password: fixture.key, backups: fixture.backups)
    var entry = EntryDraft(groupID: await writer.snapshot().rootID)
    entry.title = "Staged change"
    _ = try await writer.commit(.add(entry))
    let bytes = try Data(contentsOf: donor)
    let digest = VaultBackups.checksum(bytes)
    let root = await original.snapshot().rootID
    _ = try store.withHistory(for: fixture.file, rootID: root) { history in
        try history.prepare(bytes, digest: digest)
    }
    try AtomicVaultFile.install(bytes, at: fixture.file, createOnly: false, preserveMetadata: true)
    #expect(throws: VaultError.self) { try VaultSession.open(fixture.file, password: "wrong", backups: fixture.backups) }
    let before = try store.versions(for: fixture.file)
    let interrupted = try #require(before.first { $0.checksum == digest })
    #expect(interrupted.status == .interrupted)
    let recovered = try VaultSession.restore(interrupted, to: fixture.dir.appendingPathComponent("Recovered pending.kdbx"),
                                            password: fixture.key, backups: fixture.backups)
    #expect(await recovered.snapshot().entries.first?.id == entry.id)

    let reopened = try fixture.open()
    #expect(await reopened.snapshot().entries.first?.id == entry.id)
    let after = try store.versions(for: fixture.file)
    #expect(after.count == 2 && after.first { $0.checksum == digest }?.status == .confirmed)
}

@Test func legacyBackupAndOriginalKeyFileRemainRecoverableWithoutPrimary() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let key = fixture.dir.appendingPathComponent("Fixture.key")
    let other = fixture.dir.appendingPathComponent("other-app")
    try Data(UUID().uuidString.utf8).write(to: key)
    _ = try VaultSession.create(fixture.file, password: fixture.key, keyFile: key, backups: other)
    try FileManager.default.createDirectory(at: fixture.backups, withIntermediateDirectories: false)
    let path = fixture.file.standardizedFileURL.resolvingSymlinksInPath().path
    let legacy = fixture.backups.appendingPathComponent(VaultBackups.checksum(Data(path.utf8))).appendingPathExtension("kdbx")
    try FileManager.default.copyItem(at: fixture.file, to: legacy)

    let store = VaultBackups(directory: fixture.backups)
    _ = try VaultSession.open(fixture.file, password: fixture.key, keyFile: key, backups: fixture.backups)
    let reopenedBackups = try store.versions(for: fixture.file)
    #expect(reopenedBackups.count == 1)
    #expect(reopenedBackups.first?.status == .legacy)
    #expect(reopenedBackups.first?.file.lastPathComponent == legacy.lastPathComponent)
    try FileManager.default.removeItem(at: fixture.file)
    let catalog = try store.versions()
    let backup = try #require(catalog.first)
    #expect(backup.status == .legacy && catalog.count == 1)
    let destination = fixture.dir.appendingPathComponent("Recovered-Keyfile.kdbx")
    #expect(throws: VaultError.self) {
        try VaultSession.restore(backup, to: destination, password: fixture.key, backups: fixture.backups)
    }
    _ = try VaultSession.restore(backup, to: destination, password: fixture.key, keyFile: key, backups: fixture.backups)
    #expect(try Data(contentsOf: destination) == Data(contentsOf: legacy))
    #expect(!FileManager.default.fileExists(atPath: fixture.file.path))
}

@Test func legacyReversedRootIDBackupsRecognizedWithoutWriteAndMigratedOnSave() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let vault = try fixture.create()
    let rootID = await vault.snapshot().rootID
    let initialBytes = try Data(contentsOf: fixture.file)
    let initialDigest = VaultBackups.checksum(initialBytes)
    let fs = FileManager.default

    let pathChecksum = VaultBackups.checksum(Data(fixture.file.standardizedFileURL.resolvingSymlinksInPath().path.utf8))
    let canonicalFolder = fixture.backups.appendingPathComponent(
        pathChecksum + "-" + VaultBackups.checksum(Data(rootID.uuidString.utf8)),
        isDirectory: true
    )
    let legacyFolder = fixture.backups.appendingPathComponent(
        pathChecksum + "-" + VaultBackups.checksum(Data(rootID.legacyReversedBytes.uuidString.utf8)),
        isDirectory: true
    )
    try fs.moveItem(at: canonicalFolder, to: legacyFolder)
    try? fs.removeItem(at: legacyFolder.appendingPathComponent(".lock"))

    let beforeItems = try fs.contentsOfDirectory(at: legacyFolder, includingPropertiesForKeys: [.contentModificationDateKey])
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    let beforeMtimes = try beforeItems.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }

    let reopened = try fixture.open()
    #expect(await !reopened.backupNeedsAttention)
    #expect(!fs.fileExists(atPath: canonicalFolder.path))
    #expect(!fs.fileExists(atPath: legacyFolder.appendingPathComponent(".lock").path))
    let afterItems = try fs.contentsOfDirectory(at: legacyFolder, includingPropertiesForKeys: [.contentModificationDateKey])
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    let afterMtimes = try afterItems.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
    #expect(afterItems.map(\.lastPathComponent) == beforeItems.map(\.lastPathComponent))
    #expect(afterMtimes == beforeMtimes)

    let store = VaultBackups(directory: fixture.backups)
    #expect(try store.versions(for: fixture.file).count == 1)

    var draft = EntryDraft(groupID: rootID)
    draft.title = "Migrated"
    _ = try await reopened.commit(.add(draft))

    #expect(!fs.fileExists(atPath: legacyFolder.path))
    #expect(fs.fileExists(atPath: canonicalFolder.path))
    let versions = try store.versions(for: fixture.file)
    #expect(versions.count == 2 && versions.allSatisfy { $0.status == .confirmed })
    let expectedDigests: Set<String> = [initialDigest, VaultBackups.checksum(try Data(contentsOf: fixture.file))]
    #expect(Set(versions.compactMap(\.checksum)) == expectedDigests)
}

@Test func splitCanonicalAndLegacyBackupFoldersMergeCleanlyAndRespectRotation() async throws {
    let fixture = try Scratch()
    defer { fixture.clean() }
    let vault = try fixture.create()
    let rootID = await vault.snapshot().rootID
    var draft = EntryDraft(groupID: rootID)
    draft.title = "First"
    _ = try await vault.commit(.add(draft))
    let afterAddBytes = try Data(contentsOf: fixture.file)
    let afterAddDigest = VaultBackups.checksum(afterAddBytes)

    let donor = fixture.dir.appendingPathComponent("Donor.kdbx")
    let donorBackups = fixture.dir.appendingPathComponent("donor-backups")
    try FileManager.default.copyItem(at: fixture.file, to: donor)
    let donorSession = try VaultSession.open(donor, password: fixture.key, backups: donorBackups)
    draft.notes = "Older distinct"
    _ = try await donorSession.commit(.edit(draft))
    let olderBytes = try Data(contentsOf: donor)
    let olderDigest = VaultBackups.checksum(olderBytes)
    draft.notes = "Pending distinct"
    _ = try await donorSession.commit(.edit(draft))
    let pendingBytes = try Data(contentsOf: donor)
    let pendingDigest = VaultBackups.checksum(pendingBytes)

    let fs = FileManager.default
    let pathChecksum = VaultBackups.checksum(Data(fixture.file.standardizedFileURL.resolvingSymlinksInPath().path.utf8))
    let canonicalFolder = fixture.backups.appendingPathComponent(
        pathChecksum + "-" + VaultBackups.checksum(Data(rootID.uuidString.utf8)),
        isDirectory: true
    )
    let legacyFolder = fixture.backups.appendingPathComponent(
        pathChecksum + "-" + VaultBackups.checksum(Data(rootID.legacyReversedBytes.uuidString.utf8)),
        isDirectory: true
    )
    try fs.createDirectory(at: legacyFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try afterAddBytes.write(to: legacyFolder.appendingPathComponent(afterAddDigest).appendingPathExtension("kdbx"))
    try olderBytes.write(to: legacyFolder.appendingPathComponent(olderDigest).appendingPathExtension("kdbx"))
    try pendingBytes.write(to: legacyFolder.appendingPathComponent(pendingDigest).appendingPathExtension("pending-kdbx"))
    try Data("LegacyName".utf8).write(to: legacyFolder.appendingPathComponent(".name"))

    draft.notes = "Merge trigger"
    _ = try await vault.commit(.edit(draft))
    let afterMergeDigest = VaultBackups.checksum(try Data(contentsOf: fixture.file))

    #expect(!fs.fileExists(atPath: legacyFolder.path))
    let store = VaultBackups(directory: fixture.backups)
    let merged = try store.versions(for: fixture.file)
    let confirmed = merged.filter { $0.status == .confirmed }
    let pending = merged.filter { $0.status == .interrupted }
    #expect(confirmed.count == 4)
    #expect(Set(confirmed.compactMap(\.checksum)).count == 4)
    #expect(confirmed.compactMap(\.checksum).contains(olderDigest))
    #expect(confirmed.compactMap(\.checksum).contains(afterAddDigest))
    #expect(confirmed.compactMap(\.checksum).contains(afterMergeDigest))
    #expect(pending.map(\.checksum) == [pendingDigest])
    #expect(merged.allSatisfy { $0.file.deletingLastPathComponent().standardizedFileURL == canonicalFolder.standardizedFileURL })

    for revision in 0..<VaultBackups.retainedVersions {
        draft.notes = "Rotation \(revision)"
        _ = try await vault.commit(.edit(draft))
    }
    let trimmed = try store.versions(for: fixture.file).filter { $0.status == .confirmed }
    #expect(trimmed.count == VaultBackups.retainedVersions)
    #expect(trimmed.allSatisfy { $0.file.deletingLastPathComponent().standardizedFileURL == canonicalFolder.standardizedFileURL })
}
