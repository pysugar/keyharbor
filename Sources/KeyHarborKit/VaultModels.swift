import Foundation
import KDBXKit

public enum VaultError: LocalizedError {
    case invalidKey, wrongCredentials, unsupported, damaged, missing, changed, alreadyExists
    case readOnly(String), invalidTitle, invalidText, trashDisabled, writeFailed
    case fieldName, attachmentExists, oversized, invalidOTP, backupFailed, damagedBackup

    public var errorDescription: String? {
        switch self {
        case .invalidKey: "请选择有效的密钥文件，或输入主密码。"
        case .wrongCredentials: "无法解锁。请检查主密码和密钥文件。"
        case .unsupported: "当前版本无法读取此密码库使用的格式或加密参数。"
        case .damaged: "密码库未通过完整性检查，无法打开。"
        case .missing: "找不到所选条目或群组。"
        case .changed: "磁盘上的密码库已被修改或移动。请保留需要的改动，再锁定并重新打开文件。"
        case .alreadyExists: "此位置已有文件。请为新密码库选择其他名称。"
        case .readOnly(let reason): reason
        case .invalidTitle: "请填写名称。"
        case .invalidText: "字段中含有 KDBX 无法保存的控制字符。"
        case .trashDisabled: "此密码库已关闭回收站。"
        case .writeFailed: "保存失败。请检查磁盘空间和文件夹权限后重试。"
        case .fieldName: "请使用唯一的自定义字段名称，并避开标准登录字段。"
        case .attachmentExists: "此条目已有同名附件，请先为新文件换一个名称。"
        case .oversized: "密码库内容超出了当前版本的读取容量。"
        case .invalidOTP: "请输入有效的 Base32 密钥或基于时间的 otpauth 设置链接。"
        case .backupFailed: "无法写入或校验自动备份，主库保存已停止。请检查磁盘空间和备份目录权限。"
        case .damagedBackup: "此备份未通过完整性检查，请选择其他版本。"
        }
    }
}

public struct VaultGroup: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let path: String
    public let ancestors: [UUID]
    public let inTrash: Bool
}

public struct EntryRow: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let groupID: UUID
    public let title: String
    public let username: String
    public let website: String
    public let tags: [String]
    public let hasOTP: Bool
    public let modified: Date?
    public let inTrash: Bool
    public let searchable: Bool
    public var favorite: Bool { tags.contains { $0.caseInsensitiveCompare("Favorite") == .orderedSame } }
    public var openableURL: URL? { Self.parseOpenableURL(website) }
    public var displayHost: String? {
        guard let host = openableURL?.host, !host.isEmpty else { return nil }
        return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public static func parseOpenableURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

public struct VaultTag: Identifiable, Sendable {
    public let name: String
    public let count: Int
    public var id: String { Self.key(name) }

    public static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
    }

    public static func parse(_ input: String) -> [String] {
        names(input.components(separatedBy: CharacterSet(charactersIn: ",;，；")))
    }

    public static func names(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert(key($0)).inserted }
    }

    static func summarize(_ entries: [EntryRow]) -> [Self] {
        var counts: [String: (name: String, count: Int)] = [:]
        for row in entries where !row.inTrash {
            for name in names(row.tags) {
                let id = key(name)
                guard id != "favorite" else { continue }
                counts[id, default: (name, 0)].count += 1
            }
        }
        return counts.values.map { Self(name: $0.name, count: $0.count) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

public struct VaultIndex: Sendable {
    public let name: String
    public let version: String
    public let rootID: UUID
    public let groups: [VaultGroup]
    public let groupByID: [UUID: VaultGroup]
    public let entries: [EntryRow]
    public let tags: [VaultTag]
    public let activeCount: Int
    public let favoriteCount: Int
    public let otpCount: Int
    public let trashCount: Int
    public let groupCounts: [UUID: Int]
    public let readOnlyReason: String?
    public let canRecycle: Bool
    public let canUpgrade: Bool
}

public struct VaultField: Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    private let value: KDBX.ProtectedString.Value
    public let concealed: Bool
    var protectedBytes: SecureBytes { value.bytes }

    init(_ field: KDBX.ProtectedString) {
        key = field.key
        value = field.value
        if case .regular = field.value {
            concealed = ["password", "otp", "totp seed", "timeotp-secret-base32"].contains(key.lowercased())
        } else {
            concealed = true
        }
    }

    public func reveal() -> String { value.withRevealedString { $0 } }
}

public struct EntryDetail: Sendable {
    public let row: EntryRow
    public let fields: [VaultField]
    public let attachments: [String]
    public let historyCount: Int
    public let created: Date?
    public let expiry: Date?
    public func field(_ key: String) -> VaultField? { fields.first { $0.key == key } }
}

public struct EntryDraft: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var groupID: UUID
    public var title = ""
    public var username = ""
    public var password = ""
    public var website = ""
    public var notes = ""
    public var tags: [String] = []
    public var expiry: Date?

    public init(id: UUID = UUID(), groupID: UUID) {
        self.id = id
        self.groupID = groupID
    }

    public init(detail: EntryDetail) {
        self.init(id: detail.row.id, groupID: detail.row.groupID)
        title = detail.field("Title")?.reveal() ?? ""
        username = detail.field("UserName")?.reveal() ?? ""
        password = detail.field("Password")?.reveal() ?? ""
        website = detail.field("URL")?.reveal() ?? ""
        notes = detail.field("Notes")?.reveal() ?? ""
        tags = detail.row.tags
        expiry = detail.expiry
    }
}

public enum VaultChange: Sendable {
    case add(EntryDraft), edit(EntryDraft), favorite(UUID), recycle(UUID), restore(UUID)
    case move(entry: UUID, group: UUID)
    case addGroup(id: UUID, parent: UUID, name: String)
    case field(entry: UUID, original: String?, key: String, value: String, protected: Bool)
    case setOTP(entry: UUID, uri: String?)
    case attach(entry: UUID, file: URL)
    case restoreVersion(entry: UUID, version: Int)

    var entryID: UUID? {
        switch self {
        case .add(let draft), .edit(let draft): draft.id
        case .favorite(let id), .recycle(let id), .restore(let id), .move(let id, _),
             .field(let id, _, _, _, _), .attach(let id, _), .restoreVersion(let id, _), .setOTP(let id, _): id
        case .addGroup: nil
        }
    }
}

extension UUID {
    /// Byte-reversed mirror UUID matching what KDBXKit 2.0.0 returned for XML `<UUID>`
    /// elements before the RFC 4122 byte-order fix.
    var legacyReversedBytes: UUID {
        let u = uuid
        return UUID(uuid: (
            u.15, u.14, u.13, u.12,
            u.11, u.10, u.9, u.8,
            u.7, u.6, u.5, u.4,
            u.3, u.2, u.1, u.0
        ))
    }
}

