import AppKit
import KeyHarborKit
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers

enum LibrarySection: Hashable {
    case all, favorites, trash, codes, group(UUID), tag(String)
}

enum LibrarySheet: Identifiable {
    case entry(EntryDraft, new: Bool, focusTags: Bool = false)
    case group(UUID)
    case custom(entry: UUID, field: VaultField?)
    case history(entry: UUID, versions: [EntryDetail])
    case health(id: UUID, session: VaultSession)
    case generator(UUID)
    case otp(EntryDetail)
    case recovery(UUID)
    case largeType(id: UUID, title: String, value: String)
    var id: UUID {
        switch self {
        case .entry(let draft, _, _): draft.id
        case .group(let id), .generator(let id), .recovery(let id), .largeType(let id, _, _): id
        case .otp(let detail): detail.row.id
        case .custom(let id, _), .history(let id, _), .health(let id, _): id
        }
    }
}

@Observable @MainActor
final class LibraryModel {
    private var session: VaultSession?
    private var epoch = UUID()
    private var detailRequest = UUID()
    private var idleSince = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var monitor: SecurityMonitor?
    @ObservationIgnored private let clipboard = PrivateClipboard()
    private let touchIDStore = TouchIDStore()
    @ObservationIgnored private var biometricPrompt: LAContext?
    @ObservationIgnored private var feedbackTask: Task<Void, Never>?

    var file: URL?
    var creating = false
    var gateID = UUID()
    var busy = false
    var index: VaultIndex?
    var detail: EntryDetail?
    var selection: UUID? { didSet { if selection != oldValue { loadDetail() } } }
    var section: LibrarySection = .all { didSet { if section != oldValue { reconcileSelection() } } }
    var query = "" { didSet { if query != oldValue { reconcileSelection() } } }
    var newestFirst = false
    var searchRequest = 0
    var sheet: LibrarySheet?
    var error: String?
    var feedback: String?
    var backupNeedsAttention = false
    var recentFiles: [URL] = []
    var touchIDAvailable = false
    var touchIDEnrolled = false
    var enrollOnUnlock = false

    init() {
        recentFiles = NSDocumentController.shared.recentDocumentURLs
        monitor = SecurityMonitor(activity: { [weak self] in self?.touch() },
                                  check: { [weak self] in self?.checkIdle() },
                                  lock: { [weak self] in self?.lock() })
    }

    var canEdit: Bool { index != nil && index?.readOnlyReason == nil && !busy && sheet == nil }
    var canManageTouchID: Bool { touchIDEnrolled || (touchIDAvailable && session?.supportsTouchID == true) }
    var editableSelection: Bool { canEdit && detail?.row.inTrash == false && detail?.row.id == selection }
    var canCopyUsername: Bool {
        guard sheet == nil, let detail else { return false }
        return !detail.row.username.isEmpty || detail.field("UserName")?.concealed == true
    }
    var canCopyPassword: Bool { sheet == nil && detail?.field("Password") != nil }
    var canOpenWebsite: Bool {
        guard sheet == nil, let detail else { return false }
        if detail.row.openableURL != nil { return true }
        if let field = detail.field("URL"), field.concealed {
            return EntryRow.parseOpenableURL(field.reveal()) != nil
        }
        return false
    }
    var sectionTitle: String {
        switch section {
        case .all: "所有条目"
        case .favorites: "收藏"
        case .trash: "回收站"
        case .codes: "验证码"
        case .tag(let key): index?.tags.first { $0.id == key }?.name ?? key
        case .group(let id): index?.groups.first { $0.id == id }?.name ?? "群组"
        }
    }
    var visibleEntries: [EntryRow] {
        guard let index else { return [] }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var groupIDs = Set<UUID>()
        if case .group(let id) = section {
            groupIDs = Set(index.groups.filter { $0.id == id || $0.ancestors.contains(id) }.map(\.id))
        }
        return index.entries.filter { row in
            switch section {
            case .all: guard !row.inTrash else { return false }
            case .favorites: guard !row.inTrash && row.favorite else { return false }
            case .trash: guard row.inTrash else { return false }
            case .codes: guard !row.inTrash && row.hasOTP else { return false }
            case .tag(let key): guard !row.inTrash && row.tags.contains(where: { VaultTag.key($0) == key }) else { return false }
            case .group: guard !row.inTrash && groupIDs.contains(row.groupID) else { return false }
            }
            if !words.isEmpty, !row.searchable, section == .all || section == .favorites { return false }
            let fields = [row.title, row.username, row.website] + row.tags
            return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
        }.sorted { a, b in
            if newestFirst, a.modified != b.modified { return (a.modified ?? .distantPast) > (b.modified ?? .distantPast) }
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
        }
    }

    func openFile() {
        guard !busy, sheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.vaultType]
        panel.directoryURL = Self.defaultVaultDirectory()
        panel.prompt = "打开"
        if panel.runModal() == .OK, let url = panel.url { choose(url) }
    }

    func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentFiles = NSDocumentController.shared.recentDocumentURLs
    }

    func createFile() {
        guard !busy, sheet == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.vaultType]
        panel.directoryURL = Self.defaultVaultDirectory()
        panel.nameFieldStringValue = "我的密码库.kdbx"
        panel.prompt = "选择位置"
        if panel.runModal() == .OK, let url = panel.url {
            guard !FileManager.default.fileExists(atPath: url.path) else { error = VaultError.alreadyExists.localizedDescription; return }
            choose(url, new: true)
        }
    }

    private static var vaultType: UTType { UTType(filenameExtension: "kdbx") ?? .data }

    static func defaultVaultDirectory() -> URL {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        let folder = home.appendingPathComponent("KeyHarbor", isDirectory: true)
        var isDirectory: ObjCBool = false
        if files.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            return isDirectory.boolValue ? folder : home
        }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return folder
        } catch {
            return home
        }
    }

    func choose(_ url: URL, new: Bool = false) {
        guard !busy, sheet == nil, url.isFileURL else { return }
        lock()
        file = url
        creating = new
        refreshTouchID()
    }

    private func refreshTouchID() {
        touchIDAvailable = file != nil && TouchIDStore.available
        touchIDEnrolled = !creating && file.map(touchIDStore.contains) == true
    }

    func hasTouchID(for url: URL) -> Bool { touchIDStore.contains(url) }

    func unlockRecentWithTouchID(_ url: URL) {
        guard !busy, sheet == nil, index == nil else { return }
        choose(url)
        unlockWithTouchID()
    }

    func manageTouchID() {
        guard let file, !busy, sheet == nil else { return }
        if touchIDEnrolled {
            do { try touchIDStore.remove(file); refreshTouchID(); enrollOnUnlock = false }
            catch { self.error = "无法移除此库的 Touch ID 设置。" }
        } else if touchIDAvailable && session?.supportsTouchID == true {
            lock()
            enrollOnUnlock = true
        }
    }

    private func finishOpen(_ loaded: VaultSession, snapshot: VaultIndex, file: URL, backupWarning: Bool) {
        session = loaded
        backupNeedsAttention = backupWarning
        index = snapshot
        creating = false
        enrollOnUnlock = false
        touch()
        NSDocumentController.shared.noteNewRecentDocumentURL(file)
        recentFiles = NSDocumentController.shared.recentDocumentURLs
        reconcileSelection()
    }

    func unlockWithTouchID() {
        guard let file, !busy, session == nil, !creating, touchIDEnrolled else { return }
        let token = epoch
        let context = LAContext()
        biometricPrompt = context
        busy = true
        error = nil
        Task {
            defer {
                context.invalidate()
                if token == epoch { biometricPrompt = nil; busy = false }
            }
            do {
                let loaded = try await VaultSession.openWithTouchID(file, store: touchIDStore, context: context)
                let snapshot = await loaded.snapshot()
                let backupWarning = await loaded.backupNeedsAttention
                guard token == epoch else { return }
                finishOpen(loaded, snapshot: snapshot, file: file, backupWarning: backupWarning)
            } catch {
                if token == epoch { self.error = error.localizedDescription }
            }
        }
    }

    func unlock(password: String?, keyFile: URL?) {
        guard let file, !busy, session == nil else { return }
        let token = epoch
        let create = creating
        let enroll = enrollOnUnlock && !create && keyFile == nil && password?.isEmpty == false
        busy = true
        error = nil
        Task {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    if create { return try VaultSession.create(file, password: password, keyFile: keyFile) }
                    return try VaultSession.open(file, password: password, keyFile: keyFile)
                }.value
                let snapshot = await loaded.snapshot()
                let backupWarning = await loaded.backupNeedsAttention
                guard token == epoch else { return }
                var enrollmentFailed = false
                if enroll {
                    do {
                        let sealed = try await loaded.touchIDRecord()
                        guard token == epoch else { return }
                        try touchIDStore.install(sealed, for: file)
                        refreshTouchID()
                    } catch { enrollmentFailed = true }
                }
                guard token == epoch else { return }
                finishOpen(loaded, snapshot: snapshot, file: file, backupWarning: backupWarning)
                if enrollmentFailed { self.error = "密码库已打开，Touch ID 设置未能保存。下次仍可使用主密码。" }
            } catch {
                guard token == epoch else { return }
                self.error = error.localizedDescription
            }
            if token == epoch { busy = false }
        }
    }

    func lock() {
        biometricPrompt?.invalidate()
        biometricPrompt = nil
        enrollOnUnlock = false
        epoch = UUID()
        gateID = UUID()
        detailRequest = UUID()
        index = nil
        session = nil
        detail = nil
        selection = nil
        sheet = nil
        section = .all
        query = ""
        busy = false
        error = nil
        feedback = nil
        backupNeedsAttention = false
        feedbackTask?.cancel()
        clipboard.clearOwned()
        for window in NSApp?.windows ?? [] { window.undoManager?.removeAllActions() }
        if creating { file = nil }
        creating = false
        refreshTouchID()
    }

    private func touch() { idleSince = ProcessInfo.processInfo.systemUptime }
    private func checkIdle() {
        guard index != nil || busy else { return }
        let minutes = UserDefaults.standard.integer(forKey: SecurityPreferences.idleKey)
        if ProcessInfo.processInfo.systemUptime - idleSince >= Double(minutes > 0 ? minutes : 5) * 60 { lock() }
    }

    func focusSearch() { searchRequest += 1 }

    func showPasswordHealth() {
        guard let session, !busy, sheet == nil else { return }
        sheet = .health(id: epoch, session: session)
    }

    func showHealthEntry(_ row: EntryRow) {
        guard case .health = sheet, let index else { return }
        sheet = nil
        query = ""
        section = row.groupID == index.rootID ? .all : .group(row.groupID)
        selection = row.id
    }

    private func reconcileSelection() {
        guard index != nil else { return }
        let visible = visibleEntries
        if !visible.contains(where: { $0.id == selection }) { selection = visible.first?.id }
    }

    private func loadDetail() {
        let token = UUID()
        detailRequest = token
        detail = nil
        guard let session, let id = selection else { return }
        Task {
            do {
                let data = try await session.detail(id)
                if token == detailRequest { detail = data }
            } catch {
                if token == detailRequest { self.error = error.localizedDescription }
            }
        }
    }

    private var currentGroup: UUID? {
        if case .group(let id) = section { return id }
        return index?.rootID
    }
    func newEntry() {
        guard canEdit, let group = currentGroup else { return }
        error = nil
        var draft = EntryDraft(groupID: group)
        if section == .favorites { draft.tags = ["Favorite"] }
        if case .tag = section { draft.tags = [sectionTitle] }
        sheet = .entry(draft, new: true)
    }
    func editEntry() { editEntry(focusTags: false) }
    func editEntry(focusTags: Bool) {
        guard editableSelection, let detail else { return }
        error = nil
        sheet = .entry(EntryDraft(detail: detail), new: false, focusTags: focusTags)
    }
    func editEntry(_ id: UUID, focusTags: Bool = false) {
        guard canEdit else { return }
        if id == detail?.row.id, let detail, !detail.row.inTrash {
            error = nil
            sheet = .entry(EntryDraft(detail: detail), new: false, focusTags: focusTags)
            return
        }
        guard let session, let row = index?.entries.first(where: { $0.id == id }), !row.inTrash else { return }
        let token = epoch
        Task {
            do {
                let loaded = try await session.detail(id)
                guard token == epoch, canEdit, !loaded.row.inTrash else { return }
                error = nil
                sheet = .entry(EntryDraft(detail: loaded), new: false, focusTags: focusTags)
            } catch {
                if token == epoch { self.error = error.localizedDescription }
            }
        }
    }
    func moveEntry(_ id: UUID, to groupID: UUID) {
        guard canEdit,
              let row = index?.entries.first(where: { $0.id == id }),
              !row.inTrash,
              row.groupID != groupID else { return }
        save(.move(entry: id, group: groupID))
    }
    func newGroup() {
        guard canEdit, let parent = currentGroup else { return }
        error = nil
        sheet = .group(parent)
    }

    func customField(_ field: VaultField? = nil) {
        guard editableSelection, let id = selection else { return }
        error = nil
        sheet = .custom(entry: id, field: field)
    }

    func addAttachment() {
        guard editableSelection, let id = selection else { return }
        let token = epoch
        let panel = NSOpenPanel()
        panel.prompt = "添加附件"
        if panel.runModal() == .OK, let file = panel.url, token == epoch { save(.attach(entry: id, file: file)) }
    }

    func showHistory() {
        guard let session, let id = selection, !busy else { return }
        let token = epoch
        Task {
            do {
                let versions = try await session.history(id)
                guard token == epoch, selection == id, sheet == nil else { return }
                sheet = .history(entry: id, versions: versions)
            } catch { if token == epoch { self.error = error.localizedDescription } }
        }
    }

    func save(_ change: VaultChange) {
        guard let session, !busy, index?.readOnlyReason == nil else { return }
        let token = epoch
        busy = true
        error = nil
        Task {
            do {
                let updated = try await session.commit(change)
                let backupWarning = await session.backupNeedsAttention
                guard token == epoch else { return }
                backupNeedsAttention = backupWarning
                index = updated
                sheet = nil
                if case .tag(let tag) = section, !updated.tags.contains(where: { $0.id == tag }) { section = .all }
                switch change {
                case .add(let draft), .edit(let draft):
                    query = ""
                    if !visibleEntries.contains(where: { $0.id == draft.id }) { section = .group(draft.groupID) }
                    selection = draft.id
                case .addGroup(let id, _, _): section = .group(id)
                case .restore(let id): section = .all; query = ""; selection = id
                case .move(let id, let groupID):
                    query = ""
                    if !visibleEntries.contains(where: { $0.id == id }) {
                        section = groupID == updated.rootID ? .all : .group(groupID)
                    }
                    selection = id
                default: break
                }
                reconcileSelection()
                loadDetail()
                let message: String = switch change {
                case .move: backupWarning ? "已移动条目，自动备份待确认" : "已移动到群组并备份"
                default: backupWarning ? "主库已保存，自动备份待确认" : "已保存并备份"
                }
                announce(message)
            } catch {
                if token == epoch { self.error = error.localizedDescription }
            }
            if token == epoch { busy = false }
        }
    }

    func copy(_ field: VaultField) { copyText(field.reveal()) }
    func copyText(_ value: String, validUntil: Date? = nil) {
        guard index != nil else { return }
        if let delay = copyToPrivateClipboard(value, validUntil: validUntil) { announce("已复制，\(delay) 秒后清除") }
    }
    func copyGenerated(_ value: String) -> Bool { copyToPrivateClipboard(value) != nil }
    private func copyToPrivateClipboard(_ value: String, validUntil: Date? = nil) -> Int? {
        let seconds = UserDefaults.standard.integer(forKey: SecurityPreferences.clipboardKey)
        let delay = seconds > 0 ? seconds : 30
        guard clipboard.copy(value, seconds: delay, validUntil: validUntil) else { return nil }
        return min(delay, validUntil.map { max(0, Int(ceil($0.timeIntervalSinceNow))) } ?? delay)
    }
    private func withEntryDetail(_ id: UUID?, _ perform: @escaping @MainActor (EntryDetail) -> Void) {
        let targetID = id ?? selection
        guard let targetID else { return }
        if let detail, detail.row.id == targetID {
            perform(detail)
            return
        }
        guard let session else { return }
        let token = epoch
        Task {
            do {
                let loaded = try await session.detail(targetID)
                guard token == epoch else { return }
                perform(loaded)
            } catch {
                if token == epoch { self.error = error.localizedDescription }
            }
        }
    }

    func copyUsername(_ id: UUID? = nil) {
        withEntryDetail(id) { detail in
            if let field = detail.field("UserName") {
                let value = field.reveal()
                if !value.isEmpty { self.copyText(value) }
                else { self.announce("此条目未填写用户名") }
            } else {
                self.announce("此条目未填写用户名")
            }
        }
    }

    func copyPassword(_ id: UUID? = nil) {
        withEntryDetail(id) { detail in
            if let field = detail.field("Password") { self.copy(field) }
            else { self.announce("此条目未设置密码") }
        }
    }

    func copyOTP(_ id: UUID? = nil) {
        withEntryDetail(id) { detail in
            guard let code = detail.timeCode() else { self.announce("此验证码格式暂不支持"); return }
            self.copyText(code.value, validUntil: code.validUntil)
        }
    }

    func openWebsite(_ id: UUID? = nil) {
        if let id, let row = index?.entries.first(where: { $0.id == id }), let url = row.openableURL {
            NSWorkspace.shared.open(url)
            return
        }
        withEntryDetail(id) { detail in
            if let url = detail.row.openableURL ?? detail.field("URL").flatMap({ EntryRow.parseOpenableURL($0.reveal()) }) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func showLargeType(title: String, value: String) {
        guard index != nil, sheet == nil, !value.isEmpty else { return }
        error = nil
        sheet = .largeType(id: UUID(), title: title, value: value)
    }

    func showLargeTypePassword() {
        guard let detail, detail.row.id == selection, let field = detail.field("Password") else { return }
        showLargeType(title: detail.row.title, value: field.reveal())
    }
    func showGenerator() {
        guard !busy, sheet == nil else { return }
        sheet = .generator(UUID())
    }
    func configureOTP() {
        guard editableSelection, let detail else { return }
        error = nil
        sheet = .otp(detail)
    }

    func showBackup() {
        guard let session else { return }
        let token = epoch
        Task {
            let url = await session.existingBackup()
            guard token == epoch else { return }
            if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else { announce("暂无已确认的自动备份") }
        }
    }

    func showRecovery() {
        guard !busy, sheet == nil else { return }
        error = nil
        sheet = .recovery(UUID())
    }

    @discardableResult
    func restoreBackup(_ backup: VaultBackup, password: String?, keyFile: URL?) -> Bool {
        guard case .recovery = sheet, !busy else { return false }
        let token = epoch
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.vaultType]
        panel.directoryURL = Self.defaultVaultDirectory()
        panel.nameFieldStringValue = backup.vaultName + "-恢复.kdbx"
        panel.prompt = "验证并另存"
        guard panel.runModal() == .OK, let destination = panel.url, token == epoch else { return false }
        busy = true
        error = nil
        Task {
            defer { if token == epoch { busy = false } }
            do {
                let restored = try await Task.detached(priority: .userInitiated) {
                    try VaultSession.restore(backup, to: destination, password: password, keyFile: keyFile)
                }.value
                let updated = await restored.snapshot()
                let backupWarning = await restored.backupNeedsAttention
                guard token == epoch else { return }
                file = destination
                sheet = nil
                section = .all
                query = ""
                selection = nil
                finishOpen(restored, snapshot: updated, file: destination, backupWarning: backupWarning)
                refreshTouchID()
                announce("已打开恢复副本")
            } catch {
                if token == epoch { self.error = error.localizedDescription }
            }
        }
        return true
    }

    func upgradeCopy() {
        guard let session, index?.canUpgrade == true, let file, !busy else { return }
        let token = epoch
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.vaultType]
        panel.directoryURL = Self.defaultVaultDirectory()
        panel.nameFieldStringValue = file.deletingPathExtension().lastPathComponent + "-4.1.kdbx"
        panel.prompt = "另存并打开"
        guard panel.runModal() == .OK, let destination = panel.url, token == epoch else { return }
        busy = true
        Task {
            do {
                let upgraded = try await session.upgradeCopy(to: destination)
                let updated = await upgraded.snapshot()
                let backupWarning = await upgraded.backupNeedsAttention
                guard token == epoch else { return }
                self.session = upgraded
                self.file = destination
                refreshTouchID()
                index = updated
                backupNeedsAttention = backupWarning
                NSDocumentController.shared.noteNewRecentDocumentURL(destination)
                recentFiles = NSDocumentController.shared.recentDocumentURLs
                loadDetail()
                announce("已打开 KDBX 4.1 副本")
            } catch {
                if token == epoch { self.error = error.localizedDescription }
            }
            if token == epoch { busy = false }
        }
    }

    func exportAttachment(_ name: String) {
        guard let id = selection, let session else { return }
        let token = epoch
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (name as NSString).lastPathComponent
        panel.prompt = "导出附件"
        guard panel.runModal() == .OK, let target = panel.url, token == epoch else { return }
        Task {
            do {
                let bytes = try await session.attachment(name, entryID: id)
                guard token == epoch else { return }
                try bytes.write(to: target, options: .withoutOverwriting)
                announce("附件已导出")
            } catch {
                if token == epoch { self.error = error.localizedDescription }
            }
        }
    }

    private func announce(_ text: String) {
        feedbackTask?.cancel()
        feedback = text
        feedbackTask = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            feedback = nil
        }
    }
}
