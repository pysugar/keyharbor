import Foundation
import KDBXKit

extension KDBX.Group {
    func path(to id: UUID) -> [Int]? {
        if uuid == id { return [] }
        for (index, child) in groups.enumerated() {
            if let rest = child.path(to: id) { return [index] + rest }
        }
        return nil
    }

    func location(of id: UUID) -> (group: UUID, entry: Int)? {
        if let index = entries.firstIndex(where: { $0.uuid == id }) { return (uuid, index) }
        for child in groups {
            if let found = child.location(of: id) { return found }
        }
        return nil
    }

    subscript(path: ArraySlice<Int>) -> KDBX.Group {
        get {
            guard let head = path.first else { return self }
            return groups[head][path.dropFirst()]
        }
        set {
            guard let head = path.first else { self = newValue; return }
            groups[head][path.dropFirst()] = newValue
        }
    }
}

extension KDBX.Entry {
    func row(in group: UUID, trashed: Bool, searchable: Bool) -> EntryRow {
        func visible(_ key: String) -> String {
            guard let field = strings.first(where: { $0.key == key }), case .regular = field.value else { return "" }
            return field.value.revealedString
        }
        let title = visible("Title")
        return EntryRow(id: uuid, groupID: group, title: title.isEmpty ? "未命名或受保护的条目" : title,
                        username: visible("UserName"), website: visible("URL"), tags: tags,
                        hasOTP: strings.contains { TimeCode.secretFields.contains($0.key) },
                        modified: times?.lastModificationTime, inTrash: trashed, searchable: searchable)
    }

    mutating func update(_ draft: EntryDraft, protection: KDBX.MemoryProtectionConfig?) throws {
        let values = [("Title", draft.title, protection?.protectTitle), ("UserName", draft.username, protection?.protectUserName),
                      ("Password", draft.password, true), ("URL", draft.website, protection?.protectURL),
                      ("Notes", draft.notes, protection?.protectNotes)]
        for (key, text, protect) in values {
            try validateXMLText(text)
            let index = strings.firstIndex { $0.key == key }
            if let index, strings[index].value.bytes.withUnsafeBytes({ text.utf8.elementsEqual($0) }) { continue }
            var value: KDBX.ProtectedString.Value = protect == true ? .innerProtected(text) : .regular(text)
            if let index {
                switch strings[index].value {
                case .memoryProtected where protect != true: value = .memoryProtected(text)
                case .innerProtected, .lazyInnerCipher: value = .innerProtected(text)
                default: break
                }
                strings[index] = .init(key: key, value: value)
            } else {
                strings.append(.init(key: key, value: value))
            }
        }
        for tag in draft.tags { try validateXMLText(tag) }
        tags = draft.tags
        let currentExpiry = times?.expires == true ? times?.expiryTime : nil
        if currentExpiry != draft.expiry {
            if times == nil { times = .init() }
            times?.expires = draft.expiry != nil
            if let expiry = draft.expiry { times?.expiryTime = expiry }
        }
    }
}

private func validateXMLText(_ text: String) throws {
    guard text.unicodeScalars.allSatisfy({
        let n = $0.value
        return n == 9 || n == 10 || n == 13 || (n >= 32 && n != 0xfffe && n != 0xffff)
    }) else { throw VaultError.invalidText }
}

extension KDBXContent {
    var readOnlyReason: String? {
        if !parserWarnings.isEmpty { return "此库含有无法完整回写的数据，已以只读方式打开。" }
        if legacyFormatNotice != nil { return "KDBX 3.1 只读。另存为 KDBX 4.1 副本后即可编辑。" }
        return nil
    }

    func index(fallbackName: String, isBackup: Bool = false) -> VaultIndex {
        var groups: [VaultGroup] = []
        var entries: [EntryRow] = []
        func visit(_ group: KDBX.Group, path: [String], ancestors: [UUID], trashed: Bool, searchable: Bool) {
            let bin = trashed || group.uuid == database.meta.recycleBinUUID
            var search = searchable
            if case .value(let enabled) = group.enableSearching { search = enabled }
            let name = group.name.flatMap { $0.isEmpty ? nil : $0 } ?? "未命名群组"
            let names = path + [name]
            groups.append(.init(id: group.uuid, name: name, path: names.joined(separator: " / "), ancestors: ancestors, inTrash: bin))
            entries += group.entries.map { $0.row(in: group.uuid, trashed: bin, searchable: search) }
            for child in group.groups {
                visit(child, path: names, ancestors: ancestors + [group.uuid], trashed: bin, searchable: search)
            }
        }
        visit(database.root.group, path: [], ancestors: [], trashed: false, searchable: true)
        let groupByID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var activeCount = 0
        var favoriteCount = 0
        var otpCount = 0
        var trashCount = 0
        var groupCounts: [UUID: Int] = [:]
        for row in entries {
            if row.inTrash {
                trashCount += 1
            } else {
                activeCount += 1
                if row.favorite { favoriteCount += 1 }
                if row.hasOTP { otpCount += 1 }
                groupCounts[row.groupID, default: 0] += 1
                if let group = groupByID[row.groupID] {
                    for ancestor in group.ancestors {
                        groupCounts[ancestor, default: 0] += 1
                    }
                }
            }
        }
        let name = database.meta.databaseName.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName
        let reason = isBackup ? "这是加密备份。可在「从备份恢复」中另存为可编辑的密码库。" : readOnlyReason
        return VaultIndex(name: name, version: header.formatVersion.description, rootID: database.root.group.uuid,
                          groups: groups, groupByID: groupByID, entries: entries, tags: VaultTag.summarize(entries),
                          activeCount: activeCount, favoriteCount: favoriteCount, otpCount: otpCount,
                          trashCount: trashCount, groupCounts: groupCounts, readOnlyReason: reason,
                          canRecycle: database.meta.recycleBinEnabled != false,
                          canUpgrade: !isBackup && legacyFormatNotice != nil && parserWarnings.isEmpty)
    }

    mutating func apply(_ change: VaultChange) throws {
        if let reason = readOnlyReason { throw VaultError.readOnly(reason) }
        let now = Date()
        var root = database.root.group
        func groupPath(_ id: UUID, allowTrash: Bool = false) throws -> ArraySlice<Int> {
            guard let path = root.path(to: id) else { throw VaultError.missing }
            if !allowTrash, let bin = database.meta.recycleBinUUID, let binPath = root.path(to: bin), path.starts(with: binPath) {
                throw VaultError.missing
            }
            return path[...]
        }
        switch change {
        case let .addGroup(id, parent, name):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw VaultError.invalidTitle }
            try validateXMLText(name)
            let path = try groupPath(parent)
            guard root.path(to: id) == nil else { throw VaultError.alreadyExists }
            root[path].groups.append(.init(uuid: id, name: name, iconID: 48, times: .init(creationTime: now, lastModificationTime: now)))
        case .add(let draft):
            guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw VaultError.invalidTitle }
            guard root.location(of: draft.id) == nil else { throw VaultError.alreadyExists }
            let path = try groupPath(draft.groupID)
            var entry = KDBX.Entry(uuid: draft.id, times: .init(creationTime: now, lastModificationTime: now, lastAccessTime: now, locationChanged: now))
            try entry.update(draft, protection: database.meta.memoryProtection)
            root[path].entries.append(entry)
        case .edit, .favorite, .recycle, .restore, .move, .field, .setOTP, .attach, .restoreVersion:
            guard let id = change.entryID, let location = root.location(of: id) else { throw VaultError.missing }
            let restoring: Bool = if case .restore = change { true } else { false }
            let source = try groupPath(location.group, allowTrash: restoring)
            let original = root[source].entries[location.entry]
            var entry = original
            var destination = location.group
            switch change {
            case .setOTP(_, let uri):
                if let uri {
                    guard TimeCode.read(uri) != nil else { throw VaultError.invalidOTP }
                    try validateXMLText(uri)
                }
                entry.strings.removeAll { TimeCode.configurationFields.contains($0.key) }
                if let uri { entry.strings.append(.init(key: "otp", value: .innerProtected(uri))) }
            case .field(_, let oldKey, let name, let text, let protect):
                let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let standard = ["title", "username", "password", "url", "notes"]
                guard !key.isEmpty, !standard.contains(key.lowercased()),
                      oldKey.map({ !standard.contains($0.lowercased()) }) ?? true,
                      !entry.strings.contains(where: { $0.key != oldKey && $0.key == key }) else { throw VaultError.fieldName }
                try validateXMLText(key)
                try validateXMLText(text)
                let field = KDBX.ProtectedString(key: key, value: protect ? .innerProtected(text) : .regular(text))
                if let oldKey {
                    guard let offset = entry.strings.firstIndex(where: { $0.key == oldKey }) else { throw VaultError.missing }
                    entry.strings[offset] = field
                } else { entry.strings.append(field) }
            case .attach(_, let file):
                let name = file.lastPathComponent
                try validateXMLText(name)
                guard !entry.binaries.contains(where: { $0.key == name }) else { throw VaultError.attachmentExists }
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard let size, size <= KDBXReader.maxDecompressedPayloadSize else { throw VaultError.oversized }
                let data = try Data(contentsOf: file)
                let ref = UInt32(innerHeader.binaryContent.count)
                innerHeader.binaryContent.append(.init(shouldBeProtected: true, data: data))
                entry.binaries.append(.init(key: name, value: .ref(ref)))
            case .restoreVersion(_, let version):
                guard entry.history.indices.contains(version) else { throw VaultError.missing }
                entry = original.history[version]
                entry.uuid = original.uuid
                entry.history = original.history
                entry.previousParentGroup = original.previousParentGroup
                entry.times?.locationChanged = original.times?.locationChanged
            case .edit(let draft):
                guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw VaultError.invalidTitle }
                _ = try groupPath(draft.groupID)
                destination = draft.groupID
                try entry.update(draft, protection: database.meta.memoryProtection)
            case .favorite:
                if entry.tags.contains(where: { $0.caseInsensitiveCompare("Favorite") == .orderedSame }) {
                    entry.tags.removeAll { $0.caseInsensitiveCompare("Favorite") == .orderedSame }
                } else { entry.tags.append("Favorite") }
            case .restore:
                guard let bin = database.meta.recycleBinUUID, let binPath = root.path(to: bin), source.starts(with: binPath) else { throw VaultError.missing }
                destination = original.previousParentGroup.flatMap { (try? groupPath($0)) != nil ? $0 : nil } ?? root.uuid
            case .move(_, let targetGroupID):
                _ = try groupPath(targetGroupID)
                if targetGroupID == location.group { return }
                destination = targetGroupID
            case .recycle:
                guard database.meta.recycleBinEnabled != false else { throw VaultError.trashDisabled }
                if let bin = database.meta.recycleBinUUID, root.path(to: bin) != nil {
                    destination = bin
                } else {
                    destination = UUID()
                    root.groups.append(.init(uuid: destination, name: "Recycle Bin", iconID: 43,
                                             times: .init(creationTime: now, lastModificationTime: now),
                                             enableAutoType: .value(false), enableSearching: .value(false)))
                    database.meta.recycleBinUUID = destination
                }
            default: throw VaultError.missing
            }
            if entry != original {
                var prior = original
                prior.history = []
                entry.history.append(prior)
                trimHistory(&entry)
            }
            if entry.times == nil { entry.times = .init(creationTime: now) }
            entry.times?.lastModificationTime = now
            if destination == location.group {
                root[source].entries[location.entry] = entry
            } else {
                let target = try groupPath(destination, allowTrash: true)
                entry.previousParentGroup = location.group
                entry.times?.locationChanged = now
                root[source].entries.remove(at: location.entry)
                root[target].entries.append(entry)
            }
        }
        database.root.group = root
    }

    private func trimHistory(_ entry: inout KDBX.Entry) {
        let meta = database.meta
        let count: Int = switch meta.historyMaxItems {
        case .value(let value): Int(value)
        case .unlimited: .max
        case nil: 10
        }
        entry.history = Array(entry.history.suffix(count))
        let limit: UInt64
        switch meta.historyMaxSize {
        case .value(let value): limit = value
        case .unlimited: return
        case nil: limit = 6 * 1024 * 1024
        }
        var bytes: UInt64 = 0
        var retained = 0
        for version in entry.history.reversed() {
            for field in version.strings { bytes += UInt64(field.key.utf8.count + field.value.bytes.count) }
            for file in version.binaries {
                bytes += UInt64(file.key.utf8.count + (file.value.inlineByteCount ?? 0))
                if case .ref(let index) = file.value, Int(index) < innerHeader.binaryContent.count {
                    bytes += UInt64(innerHeader.binaryContent[Int(index)].count)
                }
            }
            for item in version.customData { bytes += UInt64(item.key.utf8.count + item.value.utf8.count) }
            for pair in version.autoType?.association ?? [] { bytes += UInt64(pair.window.utf8.count + pair.keystrokeSequence.utf8.count) }
            bytes += UInt64(version.tags.reduce(0) { $0 + $1.utf8.count })
            guard bytes <= limit else { break }
            retained += 1
        }
        entry.history = Array(entry.history.suffix(retained))
    }
}
