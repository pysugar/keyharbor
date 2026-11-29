import CryptoKit
import CZxcvbn
import Darwin
import Foundation
import KDBXKit

public enum PasswordIssue: CaseIterable, Hashable, Sendable {
    case reused, weak, expired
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
                if password.withUnsafeBytes({ $0.contains(0x7B) }), password.withRevealedString({
                    $0.range(of: #"\{REF:[TUPANI]@[TUPANIO]:[^}]+\}"#, options: [.caseInsensitive, .regularExpression]) != nil
                }) { continue }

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

private func isWeakPassword(_ bytes: UnsafeRawBufferPointer) -> Bool {
    // Bound zxcvbn's work on very long inputs, as KeePassXC does.
    let count = min(bytes.count, 256)
    return withUnsafeTemporaryAllocation(of: CChar.self, capacity: count + 1) { buffer in
        let base = buffer.baseAddress!
        memcpy(base, bytes.baseAddress!, count)
        base[count] = 0
        defer { _ = memset_s(base, count + 1, 0, count + 1) }
        let bits = ZxcvbnMatch(base, nil, nil) * Double(bytes.count) / Double(count)
        return bits < 75
    }
}
