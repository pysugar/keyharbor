import AppKit
import Foundation
import KDBXKit
import CryptoKit
import CoreImage.CIFilterBuiltins
import ImageIO
import LocalAuthentication
import UniformTypeIdentifiers
import Testing
@testable import KeyHarborKit

struct Scratch {
    let dir: URL
    var file: URL { dir.appendingPathComponent("Fixture.kdbx") }
    var backups: URL { dir.appendingPathComponent("copies") }
    let key = UUID().uuidString
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    func clean() { try? FileManager.default.removeItem(at: dir) }
    func create() throws -> VaultSession { try .create(file, password: key, backups: backups) }
    func open() throws -> VaultSession { try .open(file, password: key, backups: backups) }
}

@Test func healthReportAndExpiryRoundTrip() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    let root = await vault.snapshot().rootID
    var first = EntryDraft(groupID: root)
    first.title = "Sample A"
    first.password = "password"
    first.expiry = Date(timeIntervalSince1970: 1_600_000_000)
    var second = EntryDraft(groupID: root)
    second.title = "Sample B"
    second.password = first.password
    _ = try await vault.commit(.add(first))
    _ = try await vault.commit(.add(second))
    let opened = try s.open()
    let before = try Data(contentsOf: s.file)
    #expect(try await opened.passwordIssues() == [first.id: [.reused, .weak, .expired], second.id: [.reused, .weak]])
    #expect(try Data(contentsOf: s.file) == before)
    var revised = try await EntryDraft(detail: opened.detail(first.id))
    #expect(revised.expiry == first.expiry)
    revised.expiry = nil
    revised.password = "g?T4m&RH7yXf!E62Zn8@Lw5"
    _ = try await opened.commit(.edit(revised))
    let changed = try s.open()
    #expect(try await changed.detail(first.id).expiry == nil)
    #expect(try await changed.passwordIssues() == [second.id: [.weak]])
    _ = try await changed.commit(.recycle(second.id))
    #expect(try await changed.passwordIssues().isEmpty)
}

@Test func healthScanRespectsExclusionsAndExactPasswordBytes() throws {
    var db = KDBXContent.makeEmpty(databaseName: "Health", generator: "Tests").database
    func sample(_ password: String) -> KDBX.Entry {
        var entry = KDBX.Entry(uuid: UUID())
        entry.strings = [.init(key: "Password", value: .innerProtected(password))]
        return entry
    }
    let first = sample("caf\u{00e9}")
    let second = sample("cafe\u{0301}")
    var excluded = sample("caf\u{00e9}")
    excluded.qualityCheck = false
    let reference = "{REF:P@I:00000000000000000000000000000001}"
    db.root.group.entries = [first, second, excluded, sample(""), sample(reference), sample(reference)]
    var templateGroup = KDBX.Group(uuid: UUID(), name: "Templates")
    templateGroup.entries = [sample("caf\u{00e9}")]
    db.meta.entryTemplatesGroup = templateGroup.uuid
    db.root.group.groups.append(templateGroup)
    #expect(try db.passwordIssues(at: .now) == [first.uuid: [.weak], second.uuid: [.weak]])
}

@Test func editsAndRecyclePreserveIdentityAndHistory() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    let root = await vault.snapshot().rootID
    let group = UUID()
    _ = try await vault.commit(.addGroup(id: group, parent: root, name: "工作/项目"))
    var first = EntryDraft(groupID: root)
    first.title = "同名条目"
    first.password = PasswordGenerator.generate()
    first.username = "fixture"
    var second = EntryDraft(groupID: root)
    second.title = first.title
    _ = try await vault.commit(.add(first))
    _ = try await vault.commit(.add(second))
    first.username = ""
    first.notes = "备注一\n备注二"
    first.groupID = group
    _ = try await vault.commit(.edit(first))
    _ = try await vault.commit(.favorite(first.id))
    let other = try await vault.detail(second.id)
    #expect(!other.row.favorite && other.historyCount == 0)
    _ = try await vault.commit(.recycle(first.id))
    let trashed = try await vault.detail(first.id)
    #expect(trashed.row.inTrash)
    let trashChecksum = VaultBackups.checksum(try Data(contentsOf: s.file))
    _ = try await vault.commit(.restore(first.id))
    let reloaded = try s.open()
    let saved = try await reloaded.detail(first.id)
    #expect(saved.row.groupID == group && !saved.row.inTrash && saved.row.favorite)
    #expect(saved.historyCount == 2 && saved.row.username.isEmpty)
    #expect(saved.field("Notes")?.reveal() == first.notes)
    #expect(saved.field("Password")?.concealed == true)
    #expect(saved.field("Password")?.reveal() == first.password)
    let versions = try VaultBackups(directory: s.backups).versions(for: s.file)
    let trashBackup = try #require(versions.first { $0.checksum == trashChecksum })
    let previous = try VaultSession.open(trashBackup.file, password: s.key, backups: s.backups)
    #expect(try await previous.detail(first.id).row.inTrash)
    let mode = try FileManager.default.attributesOfItem(atPath: s.file.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o600)
}

@Test func staleAndFailedWritesLeaveBothVersionsIntact() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let first = try s.create()
    let second = try s.open()
    var draft = EntryDraft(groupID: await first.snapshot().rootID)
    draft.title = "测试条目"
    _ = try await first.commit(.add(draft))
    let before = try Data(contentsOf: s.file)
    await #expect(throws: VaultError.self) { try await second.commit(.add(draft)) }
    #expect(await second.snapshot().entries.isEmpty)
    #expect(try Data(contentsOf: s.file) == before)
    #expect(throws: VaultError.self) { try s.create() }
    #expect(throws: VaultError.self) { try VaultSession.open(s.file, password: UUID().uuidString, backups: s.backups) }
    let blocked = s.dir.appendingPathComponent("not-a-directory")
    try Data().write(to: blocked)
    let session = try VaultSession.open(s.file, password: s.key, backups: blocked)
    #expect(await session.backupNeedsAttention)
    await #expect(throws: (any Error).self) { try await session.commit(.favorite(draft.id)) }
    #expect(try await !session.detail(draft.id).row.favorite)
    #expect(try Data(contentsOf: s.file) == before)
}

@Test func keyFilesAndTampering() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let file = s.dir.appendingPathComponent("fixture.key")
    try Data(UUID().uuidString.utf8).write(to: file)
    _ = try VaultSession.create(s.file, password: nil, keyFile: file, backups: s.backups)
    _ = try VaultSession.open(s.file, password: nil, keyFile: file, backups: s.backups)
    #expect(throws: VaultError.self) { try VaultSession.open(s.file, password: "", keyFile: file, backups: s.backups) }
    let combined = s.dir.appendingPathComponent("combined.kdbx")
    _ = try VaultSession.create(combined, password: s.key, keyFile: file, backups: s.backups)
    _ = try VaultSession.open(combined, password: s.key, keyFile: file, backups: s.backups)
    #expect(throws: VaultError.self) { try VaultSession.open(combined, password: s.key, backups: s.backups) }
    var bytes = try Data(contentsOf: combined)
    bytes[bytes.count - 12] ^= 0x80
    try bytes.write(to: combined)
    #expect(throws: VaultError.self) { try VaultSession.open(combined, password: s.key, keyFile: file, backups: s.backups) }
}

let cliURL = ["/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli", "/opt/homebrew/bin/keepassxc-cli", "/usr/local/bin/keepassxc-cli"]
    .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }

@discardableResult
func cli(_ args: [String], input: [String]) throws -> Data {
    let process = Process()
    guard let cliURL else { throw CocoaError(.fileNoSuchFile) }
    process.executableURL = cliURL
    process.arguments = args
    let stdin = Pipe(), stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    try process.run()
    if !input.isEmpty {
        try stdin.fileHandleForWriting.write(contentsOf: Data((input.joined(separator: "\n") + "\n").utf8))
    }
    try stdin.fileHandleForWriting.close()
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0, "KeePassXC CLI failed for \(args.first ?? "")")
    return data
}

@Test(.enabled(if: cliURL != nil)) func keePassXCRoundTrip() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    var draft = EntryDraft(groupID: await vault.snapshot().rootID)
    draft.title = "Interop"
    draft.password = PasswordGenerator.generate()
    _ = try await vault.commit(.add(draft))
    let output = try cli(["show", "-q", "-a", "Password", s.file.path, draft.title], input: [s.key])
    #expect(output == Data((draft.password + "\n").utf8))
    let attachment = s.dir.appendingPathComponent("sample.txt")
    let payload = Data("sample\n".utf8)
    try payload.write(to: attachment)
    try cli(["attachment-import", "-q", s.file.path, draft.title, "sample", attachment.path], input: [s.key])
    let reread = try s.open()
    #expect(await reread.snapshot().readOnlyReason == nil)
    draft.notes = "回写后的备注"
    _ = try await reread.commit(.edit(draft))
    #expect(try await reread.attachment("sample", entryID: draft.id) == payload)
    let check = try cli(["show", "-q", "-a", "Notes", s.file.path, draft.title], input: [s.key])
    #expect(check == Data((draft.notes + "\n").utf8))
    let roundTrip = s.dir.appendingPathComponent("roundtrip.txt")
    try cli(["attachment-export", "-q", s.file.path, draft.title, "sample", roundTrip.path], input: [s.key])
    #expect(try Data(contentsOf: roundTrip) == payload)
}

@Test func customFieldsAttachmentsAndHistoryRestore() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    var draft = EntryDraft(groupID: await vault.snapshot().rootID)
    draft.title = "Fixture"
    _ = try await vault.commit(.add(draft))
    let uri = "otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    _ = try await vault.commit(.field(entry: draft.id, original: nil, key: "otp", value: uri, protected: true))
    await #expect(throws: VaultError.self) { try await vault.commit(.field(entry: draft.id, original: nil, key: "otp", value: "", protected: false)) }
    let payload = s.dir.appendingPathComponent("fixture.txt")
    try Data("fixture".utf8).write(to: payload)
    _ = try await vault.commit(.attach(entry: draft.id, file: payload))
    let new = try await vault.detail(draft.id)
    #expect(new.field("otp")?.concealed == true && new.attachments == ["fixture.txt"])
    await #expect(throws: VaultError.self) { try await vault.commit(.attach(entry: draft.id, file: payload)) }
    let history = try await vault.history(draft.id)
    #expect(history.count == 2 && history[0].field("otp") == nil && history[1].field("otp")?.reveal() == uri)
    _ = try await vault.commit(.restoreVersion(entry: draft.id, version: 0))
    let reverted = try await s.open().detail(draft.id)
    #expect(reverted.field("otp") == nil && reverted.attachments.isEmpty && reverted.historyCount == 3)
    _ = try await vault.commit(.restoreVersion(entry: draft.id, version: 2))
    let restored = try s.open()
    #expect(try await restored.attachment("fixture.txt", entryID: draft.id) == Data("fixture".utf8))
}

private let upstreamData = ProcessInfo.processInfo.environment["KEEPASSXC_TEST_DATA"].map { URL(fileURLWithPath: $0) }

@Test(.enabled(if: upstreamData != nil)) func readsOfficialFixturesAndPreservesExtras() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let original = try #require(upstreamData).appendingPathComponent("Format400.kdbx")
    try FileManager.default.copyItem(at: original, to: s.file)
    let vault = try VaultSession.open(s.file, password: "t", backups: s.backups)
    let snapshot = await vault.snapshot()
    #expect(snapshot.version == "4.0")
    let id = try #require(snapshot.entries.first?.id)
    let detail = try await vault.detail(id)
    #expect(detail.field("Format400")?.reveal() == "Format400")
    var draft = EntryDraft(detail: detail)
    draft.username = ""
    _ = try await vault.commit(.edit(draft))
    let copy = try VaultSession.open(s.file, password: "t", backups: s.backups)
    #expect(try await copy.detail(id).field("Format400")?.reveal() == "Format400")
    #expect(try await copy.attachment("Format400", entryID: id) == Data("Format400\n".utf8))

    let legacy = try #require(upstreamData).appendingPathComponent("NewDatabase.kdbx")
    let oldCopy = s.dir.appendingPathComponent("legacy.kdbx")
    try FileManager.default.copyItem(at: legacy, to: oldCopy)
    let old = try VaultSession.open(oldCopy, password: "a", backups: s.backups)
    let oldIndex = await old.snapshot()
    #expect(oldIndex.version == "3.1" && oldIndex.readOnlyReason != nil)
    await #expect(throws: VaultError.self) { try await old.commit(.add(EntryDraft(groupID: oldIndex.rootID))) }
    let newFile = s.dir.appendingPathComponent("updated.kdbx")
    let upgraded = try await old.upgradeCopy(to: newFile)
    #expect(await upgraded.snapshot().version == "4.1")
    let newIndex = await upgraded.snapshot()
    #expect(newIndex.entries.map(\.id) == oldIndex.entries.map(\.id))
    #expect(try Data(contentsOf: oldCopy) == Data(contentsOf: legacy))
}

@Test func timeCodesAndGeneratedPasswords() throws {
    // RFC 6238 Appendix B, t = 59, SHA-1.
    let uri = "otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8"
    let otp = try #require(TimeCode.read(uri, at: Date(timeIntervalSince1970: 59)))
    #expect(otp.value == "94287082" && otp.remaining == 1)
    let almostExpired = try #require(TimeCode.read(uri, at: Date(timeIntervalSince1970: 59.9)))
    #expect(almostExpired.validUntil == Date(timeIntervalSince1970: 60))
    #expect(TimeCode.read(uri + "&algorithm=unknown") == nil)
    #expect(TimeCode.read(uri + "&encoder=steam") == nil)
    let p = PasswordGenerator.generate(length: 32)
    #expect(p.count == 32 && p.contains(where: \.isNumber) && p.contains(where: \.isLowercase) && p.contains(where: \.isUppercase))
    #expect(p.contains { !$0.isLetter && !$0.isNumber })
}

@Test func generatorRecipesUseTheSelectedAlphabetAndBundledWords() throws {
    var recipe = PasswordRecipe()
    recipe.length = 128
    let random = try #require(PasswordGenerator.generate(recipe))
    #expect(random.count == 128 && Set(random).isDisjoint(with: "Il1O0o"))
    recipe.uppercase = false
    recipe.lowercase = false
    recipe.symbols = false
    #expect(try #require(PasswordGenerator.generate(recipe)).allSatisfy { "23456789".contains($0) })
    recipe.digits = false
    #expect(PasswordGenerator.generate(recipe) == nil)
    recipe.style = .passphrase
    recipe.separator = "."
    let words = try #require(PasswordGenerator.generate(recipe)).split(separator: ".")
    #expect(PasswordGenerator.wordList.count == 7776 && words.count == 6)
    #expect(words.allSatisfy(Set(PasswordGenerator.wordList).contains))
    recipe.style = .pin
    recipe.pinLength = 12
    let pin = try #require(PasswordGenerator.generate(recipe))
    #expect(pin.count == 12 && pin.allSatisfy { "0123456789".contains($0) })
}

@Test func tagsAndOTPFollowEntriesAcrossGroupsAndTrash() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    let root = await vault.snapshot().rootID
    let nested = UUID()
    _ = try await vault.commit(.addGroup(id: nested, parent: root, name: "Nested"))
    var a = EntryDraft(groupID: root)
    var b = EntryDraft(groupID: nested)
    a.title = "A"
    b.title = "B"
    a.tags = VaultTag.parse("Work，work; Personal, Favorite")
    b.tags = ["WORK"]
    _ = try await vault.commit(.add(a))
    _ = try await vault.commit(.add(b))
    let index = await vault.snapshot()
    #expect(index.tags.map(\.id) == ["personal", "work"] && index.tags.last?.count == 2)
    _ = try await vault.commit(.field(entry: a.id, original: nil, key: "TOTP Seed", value: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", protected: true))
    _ = try await vault.commit(.field(entry: a.id, original: nil, key: "TOTP Settings", value: "30;8", protected: false))
    let date = Date(timeIntervalSince1970: 59)
    let old = try await vault.detail(a.id)
    #expect(old.row.hasOTP && old.timeCode(at: date)?.value == "94287082")
    let uri = try #require(TimeCode.setupURI("gezd gnbv gy3t qojq", label: a.title))
    _ = try await vault.commit(.setOTP(entry: a.id, uri: uri))
    let reopened = try s.open()
    let detail = try await reopened.detail(a.id)
    #expect(detail.row.hasOTP && detail.field("otp")?.concealed == true && detail.field("TOTP Seed") == nil)
    #expect(detail.timeCode(at: date)?.value == TimeCode.read(uri, at: date)?.value)
    await #expect(throws: VaultError.self) { try await reopened.commit(.setOTP(entry: a.id, uri: "otpauth://hotp/Invalid")) }
    let removed = try await reopened.commit(.setOTP(entry: a.id, uri: nil))
    let hasOTP = removed.entries.contains { $0.hasOTP }
    #expect(!hasOTP)
    let recycled = try await reopened.commit(.recycle(a.id))
    #expect(recycled.tags.count == 1 && recycled.tags.first?.count == 1)
}

@Test(.enabled(if: cliURL != nil)) func codesMatchKeePassXC() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    var row = EntryDraft(groupID: await vault.snapshot().rootID)
    row.title = "Demo"
    _ = try await vault.commit(.add(row))
    let uri = "otpauth://totp/Demo?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&algorithm=SHA256&digits=8&period=45"
    _ = try await vault.commit(.setOTP(entry: row.id, uri: uri))
    let before = try #require(TimeCode.read(uri)).value
    let output = try cli(["show", "-q", "-t", "-a", "Title", s.file.path, row.title], input: [s.key])
    let after = try #require(TimeCode.read(uri)).value
    let words = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace)
    #expect(words.contains(Substring(before)) || words.contains(Substring(after)))
}

@Test func importsSingleLocalOTPQRCode() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let uri = "otpauth://totp/Demo?secret=GEZDGNBVGY3TQOJQ"
    let generator = CIFilter.qrCodeGenerator()
    generator.message = Data(uri.utf8)
    let qr = try #require(generator.outputImage)
    let white = CIImage(color: .white).cropped(to: qr.extent.insetBy(dx: -4, dy: -4))
    let image = qr.composited(over: white).transformed(by: .init(scaleX: 8, y: 8))
    let cg = try #require(CIContext().createCGImage(image, from: image.extent))
    let file = s.dir.appendingPathComponent("test-qr.png")
    let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, cg, nil)
    try #require(CGImageDestinationFinalize(destination))
    let imported = try OTPImage.setupURI(from: file)
    #expect(imported == uri)
    let vault = try s.create()
    var login = EntryDraft(groupID: await vault.snapshot().rootID)
    login.title = "QR fixture"
    var recipe = PasswordRecipe()
    recipe.style = .passphrase
    login.password = try #require(PasswordGenerator.generate(recipe))
    _ = try await vault.commit(.add(login))
    _ = try await vault.commit(.setOTP(entry: login.id, uri: imported))
    let reopened = try await s.open().detail(login.id)
    let date = Date(timeIntervalSince1970: 59)
    #expect(reopened.field("Password")?.reveal() == login.password)
    #expect(reopened.row.hasOTP && reopened.field("otp")?.concealed == true)
    #expect(reopened.timeCode(at: date)?.value == TimeCode.read(uri, at: date)?.value)
}

@Test func keyFileUnlockCannotEnrollBiometrics() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let keyFile = s.dir.appendingPathComponent("fixture.key")
    try Data(repeating: 11, count: 32).write(to: keyFile)
    let vault = try VaultSession.create(s.file, password: s.key, keyFile: keyFile, backups: s.backups)
    #expect(!vault.supportsTouchID)
    await #expect(throws: TouchIDStore.Failure.requiresPasswordOnly) { try await vault.touchIDRecord() }
}

@Test(.enabled(if: TouchIDStore.available)) @MainActor func hardwareEnrollmentIsScopedAndRequiresInteraction() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    let dir = s.dir.appendingPathComponent("SyntheticTouchID")
    let store = TouchIDStore(directory: dir)
    #expect(!store.contains(s.file))
    let record = try await vault.touchIDRecord()
    try store.install(record, for: s.file)
    let nextLaunch = TouchIDStore(directory: dir)
    #expect(nextLaunch.contains(s.file) && !nextLaunch.contains(s.dir.appendingPathComponent("Other.kdbx")))
    let recordURL = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
    let mode = try FileManager.default.attributesOfItem(atPath: recordURL.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o600)
    let context = LAContext()
    context.interactionNotAllowed = true
    defer { context.invalidate() }
    await #expect(throws: (any Error).self) { try await VaultSession.openWithTouchID(s.file, store: nextLaunch, context: context) }
    let fields = try #require(JSONSerialization.jsonObject(with: record) as? [String: Any])
    func data(_ name: String) throws -> Data {
        let base64 = try #require(fields[name] as? String)
        return try #require(Data(base64Encoded: base64))
    }
    let rootID = try #require(fields["rootID"] as? String)
    let hardware = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data("enclaveKey"), authenticationContext: context)
    let path = s.file.standardizedFileURL.resolvingSymlinksInPath().path
    let info = Data("KeyHarbor Touch ID v1/".utf8) + Data(SHA256.hash(data: Data(path.utf8))) + Data(rootID.utf8)
    let encapsulated = try data("encapsulatedKey")
    let cipher = try data("ciphertext")
    #expect(encapsulated.count == 65 && cipher.count == 48)
    #expect(throws: (any Error).self) {
        var recipient = try HPKE.Recipient(privateKey: hardware, ciphersuite: .P256_SHA256_AES_GCM_256, info: info, encapsulatedKey: encapsulated)
        _ = try recipient.open(cipher)
    }
    try nextLaunch.remove(s.file)
    #expect(!store.contains(s.file))
}

@Test @MainActor func clipboardClearsOnlyItsOwnValue() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = PrivateClipboard(board: board)
    #expect(clipboard.copy("test-only", seconds: 30))
    #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
    board.clearContents()
    board.setString("replacement", forType: .string)
    clipboard.clearOwned()
    #expect(board.string(forType: .string) == "replacement")
    #expect(!clipboard.copy("expired", seconds: 30, validUntil: .distantPast))
    #expect(board.string(forType: .string) == "replacement")
    #expect(clipboard.copy("expires", seconds: 30, validUntil: .now.addingTimeInterval(1)))
    try await Task.sleep(for: .milliseconds(1250))
    #expect(board.string(forType: .string) == nil)
    #expect(clipboard.copy("clears-on-lock", seconds: 30))
    clipboard.clearOwned()
    #expect(board.string(forType: .string) == nil)
}

@Test func xmlV2KeyxAndV1KeyFilesInteropWithKeePassXC() async throws {
    let s = try Scratch()
    defer { s.clean() }

    let keyxURL = s.dir.appendingPathComponent("fixture.keyx")
    let keyxXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <KeyFile>
            <Meta>
                <Version>2.0</Version>
            </Meta>
            <Key>
                <Data Hash="630DCD29">
                    00010203 04050607 08090A0B 0C0D0E0F
                    10111213 14151617 18191A1B 1C1D1E1F
                </Data>
            </Key>
        </KeyFile>
        """
    try Data(keyxXML.utf8).write(to: keyxURL)

    let v1KeyURL = s.dir.appendingPathComponent("fixture-v1.key")
    let v1XML = """
        <?xml version="1.0" encoding="utf-8"?>
        <KeyFile>
            <Meta><Version>1.0</Version></Meta>
            <Key>
                <Data>AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=</Data>
            </Key>
        </KeyFile>
        """
    try Data(v1XML.utf8).write(to: v1KeyURL)

    let vault = try VaultSession.create(s.file, password: s.key, keyFile: keyxURL, backups: s.backups)
    var entry = EntryDraft(groupID: await vault.snapshot().rootID)
    entry.title = "Keyx Entry"
    entry.password = "fixture-keyx-pw"
    _ = try await vault.commit(.add(entry))
    let reopened = try VaultSession.open(s.file, password: s.key, keyFile: keyxURL, backups: s.backups)
    #expect(try await reopened.detail(entry.id).field("Password")?.reveal() == entry.password)

    let keyOnlyDB = s.dir.appendingPathComponent("keyx-only.kdbx")
    let keyOnlyVault = try VaultSession.create(keyOnlyDB, password: nil, keyFile: keyxURL, backups: s.backups)
    var keyOnlyEntry = EntryDraft(groupID: await keyOnlyVault.snapshot().rootID)
    keyOnlyEntry.title = "Keyx Only"
    keyOnlyEntry.password = "fixture-keyx-only"
    _ = try await keyOnlyVault.commit(.add(keyOnlyEntry))
    let reopenedKeyOnly = try VaultSession.open(keyOnlyDB, password: nil, keyFile: keyxURL, backups: s.backups)
    #expect(try await reopenedKeyOnly.detail(keyOnlyEntry.id).field("Password")?.reveal() == keyOnlyEntry.password)

    let v1DB = s.dir.appendingPathComponent("v1-key.kdbx")
    _ = try VaultSession.create(v1DB, password: s.key, keyFile: v1KeyURL, backups: s.backups)
    _ = try VaultSession.open(v1DB, password: s.key, keyFile: v1KeyURL, backups: s.backups)

    let badHashKeyx = s.dir.appendingPathComponent("bad-hash.keyx")
    try Data(keyxXML.replacingOccurrences(of: "630DCD29", with: "DEADBEEF").utf8).write(to: badHashKeyx)
    #expect(throws: VaultError.self) {
        try VaultSession.open(s.file, password: s.key, keyFile: badHashKeyx, backups: s.backups)
    }

    let badHexKeyx = s.dir.appendingPathComponent("bad-hex.keyx")
    let badHexXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <KeyFile>
            <Meta><Version>2.0</Version></Meta>
            <Key>
                <Data Hash="630DCD29">00010203</Data>
            </Key>
        </KeyFile>
        """
    try Data(badHexXML.utf8).write(to: badHexKeyx)
    #expect(throws: VaultError.self) {
        try VaultSession.create(s.dir.appendingPathComponent("rejected.kdbx"), password: s.key, keyFile: badHexKeyx, backups: s.backups)
    }

    if cliURL != nil {
        let output = try cli(["show", "-q", "-k", keyxURL.path, "-a", "Password", s.file.path, entry.title], input: [s.key])
        #expect(output == Data((entry.password + "\n").utf8))

        let keyOnlyOutput = try cli(["show", "-q", "--no-password", "-k", keyxURL.path, "-a", "Password", keyOnlyDB.path, keyOnlyEntry.title],
                                    input: [])
        #expect(keyOnlyOutput == Data((keyOnlyEntry.password + "\n").utf8))

        let kpxcDB = s.dir.appendingPathComponent("from-kpxc-keyx.kdbx")
        try cli(["db-create", "-q", "-p", "-t", "100", "--set-key-file", keyxURL.path, kpxcDB.path], input: [s.key, s.key])
        try cli(["add", "-q", "-k", keyxURL.path, "-p", kpxcDB.path, "FromKPXC"], input: [s.key, "from-kpxc-pw"])
        let openedFromKPXC = try VaultSession.open(kpxcDB, password: s.key, keyFile: keyxURL, backups: s.backups)
        let kpxcRow = try #require(await openedFromKPXC.snapshot().entries.first { $0.title == "FromKPXC" })
        #expect(try await openedFromKPXC.detail(kpxcRow.id).field("Password")?.reveal() == "from-kpxc-pw")
    }
}

@Test(.enabled(if: cliURL != nil)) func entryUUIDsMatchKeePassXCInRFC4122Order() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    var draft = EntryDraft(groupID: await vault.snapshot().rootID)
    draft.title = "KH Entry"
    draft.password = "pw-kh"
    _ = try await vault.commit(.add(draft))

    let shown = String(decoding: try cli(["show", "-q", s.file.path, draft.title], input: [s.key]), as: UTF8.self)
    #expect(shown.lowercased().contains("uuid: {\(draft.id.uuidString.lowercased())}"))

    try cli(["add", "-q", "-p", s.file.path, "KPXC Entry"], input: [s.key, "pw-kpxc"])
    let kpxcShown = String(decoding: try cli(["show", "-q", s.file.path, "KPXC Entry"], input: [s.key]), as: UTF8.self)
    let uuidLine = try #require(kpxcShown.split(separator: "\n").first { $0.hasPrefix("Uuid:") })
    let rawUUID = uuidLine.replacingOccurrences(of: "Uuid:", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " {}"))
    let expectedUUID = try #require(UUID(uuidString: rawUUID))

    let reopened = try s.open()
    let row = try #require(await reopened.snapshot().entries.first { $0.title == "KPXC Entry" })
    #expect(row.id == expectedUUID)
}

@Test(.enabled(if: cliURL != nil)) func kdfCipherAndNonStandardHeaderInterop() async throws {
    let s = try Scratch()
    defer { s.clean() }

    func randomBytes(_ count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    let variants: [(label: String, encryption: Header.EncryptionAlgorithm, kdf: KDFParameters)] = [
        ("aeskdf-aes", .AES256CBC, .aes(.init(salt: randomBytes(32), rounds: 10_000), additional: [:])),
        ("argon2d-chacha", .ChaCha20, .argon2d(.init(version: .v1_3, salt: randomBytes(32), iterations: 2, memory: 1 << 20, parallelism: 1),
                                               additional: [:])),
        ("argon2id-chacha", .ChaCha20, .argon2id(.init(version: .v1_3, salt: randomBytes(32), iterations: 2, memory: 1 << 20, parallelism: 1),
                                                 additional: [:]))
    ]

    for variant in variants {
        let vaultURL = s.dir.appendingPathComponent("\(variant.label).kdbx")
        var content = KDBXContent.makeEmpty(databaseName: variant.label, generator: "KeyHarborTests")
        let nonceCount = variant.encryption == .AES256CBC ? 16 : 12
        content.header = Header(
            formatVersion: .v4_1,
            encryptionAlgorithm: variant.encryption,
            compressionAlgorithm: .gzip,
            masterSalt: randomBytes(32),
            encryptionNonce: randomBytes(nonceCount),
            kdfParameters: variant.kdf,
            publicCustomData: [:]
        )
        content.database.root.group.entries = [
            .init(uuid: UUID(), strings: [
                .init(key: "Title", value: .regular("Matrix")),
                .init(key: "Password", value: .innerProtected("initial"))
            ])
        ]
        let stream = OutputStream(toMemory: ())
        stream.open()
        try KDBXWriter(to: stream).write(content, unlockData: UnlockData(masterPassword: s.key))
        let bytes = try #require(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        stream.close()
        try bytes.write(to: vaultURL)

        let session = try VaultSession.open(vaultURL, password: s.key, backups: s.backups)
        let id = try #require(await session.snapshot().entries.first?.id)
        var draft = try await EntryDraft(detail: session.detail(id))
        let updatedPassword = "edited-\(variant.label)"
        draft.password = updatedPassword
        _ = try await session.commit(.edit(draft))

        let output = try cli(["show", "-q", "-a", "Password", vaultURL.path, "Matrix"], input: [s.key])
        #expect(output == Data((updatedPassword + "\n").utf8))
    }
}

@Test func touchIDLegacyReversedRootIDCompatibility() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    let rootID = await vault.snapshot().rootID
    #expect(rootID != rootID.legacyReversedBytes)
    #expect(VaultSession.matchesRootID(rootID, expected: rootID))
    #expect(VaultSession.matchesRootID(rootID, expected: rootID.legacyReversedBytes))
    #expect(!VaultSession.matchesRootID(rootID, expected: UUID()))

    let opened = try VaultSession.open(s.file, key: UnlockData(masterPassword: s.key), supportsTouchID: true,
                                       backups: VaultBackups(directory: s.backups), expectedRoot: rootID.legacyReversedBytes)
    #expect(await opened.snapshot().rootID == rootID)

    #expect(throws: TouchIDStore.Failure.invalidRecord) {
        _ = try VaultSession.open(s.file, key: UnlockData(masterPassword: s.key), supportsTouchID: true,
                                  backups: VaultBackups(directory: s.backups), expectedRoot: UUID())
    }
}

@Test func moveEntryUpdatesGroupAndPreservesHistoryAndRejectsTrash() async throws {
    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    let rootID = await vault.snapshot().rootID
    let groupA = UUID()
    let groupB = UUID()
    _ = try await vault.commit(.addGroup(id: groupA, parent: rootID, name: "Group A"))
    _ = try await vault.commit(.addGroup(id: groupB, parent: rootID, name: "Group B"))

    var draft = EntryDraft(groupID: groupA)
    draft.title = "Movable"
    draft.password = "g?T4m&RH7yXf!E62Zn8@Lw5"
    _ = try await vault.commit(.add(draft))

    let afterSame = try await vault.commit(.move(entry: draft.id, group: groupA))
    #expect(afterSame.entries.first { $0.id == draft.id }?.groupID == groupA)
    #expect(try await vault.detail(draft.id).historyCount == 0)

    let afterMove = try await vault.commit(.move(entry: draft.id, group: groupB))
    #expect(afterMove.entries.first { $0.id == draft.id }?.groupID == groupB)
    #expect(afterMove.groupCounts[groupA, default: 0] == 0)
    #expect(afterMove.groupCounts[groupB] == 1)
    #expect(try await vault.detail(draft.id).historyCount == 0)

    _ = try await vault.commit(.recycle(draft.id))
    let trashedIndex = await vault.snapshot()
    let trashGroup = try #require(trashedIndex.groups.first { $0.inTrash })
    await #expect(throws: VaultError.self) {
        try await vault.commit(.move(entry: draft.id, group: trashGroup.id))
    }
    _ = try await vault.commit(.restore(draft.id))
    let restored = try await vault.commit(.favorite(draft.id))
    #expect(restored.entries.first { $0.id == draft.id }?.groupID == groupB)
}

@Test func passwordStrengthAndDisplayHelpers() async throws {
    #expect(PasswordStrength.evaluate("") == nil)
    #expect(PasswordStrength.evaluate("{REF:P@I:00000000000000000000000000000001}") == nil)
    let weak = try #require(PasswordStrength.evaluate("123456"))
    let strong = try #require(PasswordStrength.evaluate("g?T4m&RH7yXf!E62Zn8@Lw5"))
    #expect(weak <= .weak && strong >= .strong && weak < strong)

    let otp6 = try #require(TimeCode.read("otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",
                                          at: Date(timeIntervalSince1970: 59)))
    #expect(otp6.formattedValue == "287 082")
    let otp8 = try #require(TimeCode.read("otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8",
                                          at: Date(timeIntervalSince1970: 59)))
    #expect(otp8.formattedValue == "9428 7082")

    let webRow = EntryRow(id: UUID(), groupID: UUID(), title: "Web", username: "user",
                          website: "https://www.example.com/login", tags: [], hasOTP: false,
                          modified: nil, inTrash: false, searchable: true)
    #expect(webRow.openableURL?.absoluteString == "https://www.example.com/login")
    #expect(webRow.displayHost == "example.com")

    for invalidURL in ["javascript:alert(1)", "file:///etc/passwd", "not a url", ""] {
        let badRow = EntryRow(id: UUID(), groupID: UUID(), title: "Bad", username: "",
                              website: invalidURL, tags: [], hasOTP: false,
                              modified: nil, inTrash: false, searchable: true)
        #expect(badRow.openableURL == nil && badRow.displayHost == nil)
    }

    let s = try Scratch()
    defer { s.clean() }
    let vault = try s.create()
    let rootID = await vault.snapshot().rootID
    let parentGroup = UUID()
    let childGroup = UUID()
    _ = try await vault.commit(.addGroup(id: parentGroup, parent: rootID, name: "Parent"))
    _ = try await vault.commit(.addGroup(id: childGroup, parent: parentGroup, name: "Child"))

    var e1 = EntryDraft(groupID: parentGroup)
    e1.title = "E1"
    e1.password = "123456"
    e1.tags = ["Favorite"]
    var e2 = EntryDraft(groupID: childGroup)
    e2.title = "E2"
    e2.password = "g?T4m&RH7yXf!E62Zn8@Lw5"
    var e3 = EntryDraft(groupID: rootID)
    e3.title = "E3"
    _ = try await vault.commit(.add(e1))
    _ = try await vault.commit(.add(e2))
    _ = try await vault.commit(.add(e3))
    _ = try await vault.commit(.setOTP(entry: e2.id, uri: "otpauth://totp/E2?secret=GEZDGNBVGY3TQOJQ"))
    let index = try await vault.commit(.recycle(e3.id))

    #expect(index.activeCount == 2)
    #expect(index.favoriteCount == 1)
    #expect(index.otpCount == 1)
    #expect(index.trashCount == 1)
    #expect(index.groupCounts[rootID] == 2)
    #expect(index.groupCounts[parentGroup] == 2)
    #expect(index.groupCounts[childGroup] == 1)
    #expect(index.groupByID[childGroup]?.name == "Child")

    let d1 = try await vault.detail(e1.id)
    let d2 = try await vault.detail(e2.id)
    #expect(try #require(d1.field("Password")?.passwordStrength()) <= .weak)
    #expect(try #require(d2.field("Password")?.passwordStrength()) >= .strong)
}
