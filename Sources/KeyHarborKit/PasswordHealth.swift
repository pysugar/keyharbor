import CryptoKit
import CZxcvbn
import Darwin
import Foundation
import KDBXKit

public enum PasswordIssue: CaseIterable, Hashable, Sendable {
    case reused, weak, expired
}

public enum PasswordStrength: Int, Sendable, Comparable {
    case veryWeak = 0, weak = 1, fair = 2, strong = 3, veryStrong = 4
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    static func from(bits: Double) -> Self {
        switch bits {
        case ..<35: .veryWeak
        case ..<55: .weak
        case ..<75: .fair
        case ..<100: .strong
        default: .veryStrong
        }
    }

    public static func evaluate(_ password: String) -> Self? {
        guard !password.isEmpty, !isFieldReference(password) else { return nil }
        var copy = password
        return copy.withUTF8 { buffer in
            guard let base = buffer.baseAddress else { return nil }
            return .from(bits: passwordEntropyBits(UnsafeRawBufferPointer(start: base, count: buffer.count)))
        }
    }
}

public extension VaultField {
    /// Evaluate password strength directly over protected bytes via zxcvbn,
    /// returning nil for empty values or KeePass `{REF:...}` references.
    func passwordStrength() -> PasswordStrength? {
        let bytes = protectedBytes
        guard bytes.count > 0 else { return nil }
        if bytes.withUnsafeBytes({ $0.contains(0x7B) }),
           bytes.withRevealedString(isFieldReference) { return nil }
        return .from(bits: bytes.withUnsafeBytes(passwordEntropyBits))
    }
}

extension KDBX {
    func passwordIssues(at now: Date) throws -> [UUID: Set<PasswordIssue>] {
        let scanKey = SymmetricKey(size: .bits256)
        var seen: [Data: (id: UUID, weak: Bool)] = [:]
        var issues: [UUID: Set<PasswordIssue>] = [:]

        func visit(_ group: Group) throws {
            try Task.checkCancellation()
            guard group.uuid != meta.recycleBinUUID, group.uuid != meta.entryTemplatesGroup else { return }
            for entry in group.entries {
                try Task.checkCancellation()
                guard entry.qualityCheck != false,
                      !entry.customData.contains(where: { $0.key == "KnownBad" && $0.value.caseInsensitiveCompare("true") == .orderedSame })
                else { continue }
                if let times = entry.times, times.expires == true, let expiry = times.expiryTime, expiry <= now {
                    issues[entry.uuid, default: []].insert(.expired)
                }
                guard let value = entry.strings.first(where: { $0.key == "Password" })?.value else { continue }
                let password = value.bytes
                guard password.count > 0 else { continue }
                if password.withUnsafeBytes({ $0.contains(0x7B) }), password.withRevealedString(isFieldReference) { continue }

                // Only a per-scan keyed fingerprint survives this iteration.
                let fingerprint = password.withUnsafeBytes { bytes in
                    Data(HMAC<SHA256>.authenticationCode(for: bytes, using: scanKey))
                }
                let weak: Bool
                if let prior = seen[fingerprint] {
                    issues[prior.id, default: []].insert(.reused)
                    issues[entry.uuid, default: []].insert(.reused)
                    weak = prior.weak
                } else {
                    weak = password.withUnsafeBytes(isWeakPassword)
                    seen[fingerprint] = (entry.uuid, weak)
                }
                if weak { issues[entry.uuid, default: []].insert(.weak) }
            }
            for child in group.groups { try visit(child) }
        }

        try visit(root.group)
        return issues
    }
}

private func isFieldReference(_ text: String) -> Bool {
    text.range(of: #"\{REF:[TUPANI]@[TUPANIO]:[^}]+\}"#, options: [.caseInsensitive, .regularExpression]) != nil
}

private func passwordEntropyBits(_ bytes: UnsafeRawBufferPointer) -> Double {
    // Bound zxcvbn's work on very long inputs, as KeePassXC does.
    let count = min(bytes.count, 256)
    guard count > 0, let baseAddress = bytes.baseAddress else { return 0 }
    return withUnsafeTemporaryAllocation(of: CChar.self, capacity: count + 1) { buffer in
        let base = buffer.baseAddress!
        memcpy(base, baseAddress, count)
        base[count] = 0
        defer { _ = memset_s(base, count + 1, 0, count + 1) }
        return ZxcvbnMatch(base, nil, nil) * Double(bytes.count) / Double(count)
    }
}

private func isWeakPassword(_ bytes: UnsafeRawBufferPointer) -> Bool {
    passwordEntropyBits(bytes) < 75
}
