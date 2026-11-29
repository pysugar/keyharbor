import CryptoKit
import Foundation
import KDBXKit
import LocalAuthentication
import Security

public struct TouchIDStore: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case unavailable, invalidRecord, cancelled, denied, requiresPasswordOnly
        public var errorDescription: String? {
            switch self {
            case .unavailable: "此时无法使用 Touch ID，请用主密码解锁。"
            case .invalidRecord: "此库的快速解锁已失效，请用主密码解锁，再重新启用 Touch ID。"
            case .cancelled: "已取消 Touch ID，可以重试或使用主密码。"
            case .denied: "指纹验证未通过，可以重试或使用主密码。"
            case .requiresPasswordOnly: "Touch ID 适用于仅用主密码解锁的密码库。"
            }
        }
    }

    private struct Record: Codable {
        let version: Int
        let rootID: UUID
        let enclaveKey: Data
        let encapsulatedKey: Data
        let ciphertext: Data
    }

    private let directory: URL
    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "KeyHarbor/TouchID", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    public static var available: Bool {
        let context = LAContext()
        return SecureEnclave.isAvailable && context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .touchID
    }

    private static func fileID(_ file: URL) -> Data {
        Data(SHA256.hash(data: Data(file.standardizedFileURL.resolvingSymlinksInPath().path.utf8)))
    }
    private static func binding(_ file: URL, _ rootID: UUID) -> Data {
        Data("KeyHarbor Touch ID v1/".utf8) + fileID(file) + Data(rootID.uuidString.utf8)
    }
    private func recordURL(_ file: URL) -> URL {
        directory.appendingPathComponent(Self.fileID(file).map { String(format: "%02x", $0) }.joined() + ".json")
    }
    public func contains(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: recordURL(file).path) }

    static func seal(_ key: UnlockData, file: URL, rootID: UUID) throws -> Data {
        guard available,
              let acl = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                       [.privateKeyUsage, .biometryCurrentSet], nil) else { throw Failure.unavailable }
        let hardware = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: acl)
        var sender = try HPKE.Sender(recipientKey: hardware.publicKey, ciphersuite: .P256_SHA256_AES_GCM_256,
                                     info: binding(file, rootID))
        let sealed = try key.keyDataBytes.withUnsafeBytes { try sender.seal($0) }
        // dataRepresentation is Apple's device-sealed handle, never the private key bytes.
        return try JSONEncoder().encode(Record(version: 1, rootID: rootID, enclaveKey: hardware.dataRepresentation,
                                                encapsulatedKey: sender.encapsulatedKey, ciphertext: sealed))
    }

    public func install(_ encrypted: Data, for file: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var dir = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        try AtomicVaultFile.install(encrypted, at: recordURL(file), createOnly: false)
    }

    public func remove(_ file: URL) throws {
        do { try FileManager.default.removeItem(at: recordURL(file)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    @MainActor func recover(_ file: URL, context: LAContext) async throws -> (key: UnlockData, id: UUID) {
        let handle = try FileHandle(forReadingFrom: recordURL(file))
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: 65_537), bytes.count <= 65_536,
              let record = try? JSONDecoder().decode(Record.self, from: bytes),
              record.version == 1, record.encapsulatedKey.count == 65, record.ciphertext.count == 48 else { throw Failure.invalidRecord }
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil), context.biometryType == .touchID
        else { throw Failure.unavailable }
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        do {
            let accepted: Bool = try await withCheckedThrowingContinuation { continuation in
                context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "解锁 \(file.lastPathComponent)") { success, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: success) }
                }
            }
            guard accepted else { throw Failure.denied }
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel: throw Failure.cancelled
            case .biometryNotAvailable, .biometryNotEnrolled, .biometryLockout: throw Failure.unavailable
            default: throw Failure.denied
            }
        }
        do {
            let hardware = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.enclaveKey, authenticationContext: context)
            var recipient = try HPKE.Recipient(privateKey: hardware, ciphersuite: .P256_SHA256_AES_GCM_256,
                                               info: Self.binding(file, record.rootID), encapsulatedKey: record.encapsulatedKey)
            var raw = try recipient.open(record.ciphertext)
            defer { raw.resetBytes(in: raw.indices) }
            guard raw.count == 32 else { throw Failure.invalidRecord }
            return (UnlockData(rawKeyData: raw), record.rootID)
        } catch { throw Failure.invalidRecord }
    }
}
