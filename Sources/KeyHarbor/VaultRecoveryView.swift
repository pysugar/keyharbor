import AppKit
import KeyHarborKit
import SwiftUI
import UniformTypeIdentifiers

struct VaultRecoveryView: View {
    let model: LibraryModel
    @State private var versions: [VaultBackup] = []
    @State private var external: VaultBackup?
    @State private var selectedID: URL?
    @State private var showAll = false
    @State private var loading = true
    @State private var loadError: String?
    @State private var password = ""
    @State private var keyFile: URL?
    @State private var keyOnly = false

    private var visible: [VaultBackup] {
        guard let external else { return versions }
        return [external] + versions.filter { $0.id != external.id }
    }
    private var selected: VaultBackup? { visible.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("从备份恢复").font(.title2.bold())
                Text("选择一个版本，用该版本的解锁凭据验证后另存为新密码库。")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            HStack {
                if model.file != nil { Toggle("显示所有密码库", isOn: $showAll) }
                Spacer()
                Button("选择其他 KDBX…", action: chooseExternal)
            }.padding(.horizontal, 18).padding(.vertical, 10)
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                ContentUnavailableView("暂无自动备份", systemImage: "externaldrive",
                                       description: Text(loadError ?? "也可以选择从其他位置保存的 KDBX 文件。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(visible, selection: $selectedID) { backup in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(backup.vaultName).lineLimit(1)
                            Text(backup.capturedAt.formatted(date: .numeric, time: .standard))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(description(of: backup)).font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 2).tag(backup.id)
                }.listStyle(.inset)
            }
            if let loadError, !visible.isEmpty {
                Text(loadError).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if !keyOnly { SecureField("备份版本的主密码", text: $password).textContentType(.password) }
                HStack {
                    Button(keyFile?.lastPathComponent ?? "选择密钥文件…", action: chooseKeyFile)
                        .lineLimit(1).buttonStyle(.link)
                    if keyFile != nil {
                        Button {
                            keyFile = nil
                            keyOnly = false
                        } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).accessibilityLabel("移除密钥文件")
                        Spacer()
                        Toggle("仅使用密钥文件", isOn: $keyOnly)
                    }
                }
            }.padding(18).disabled(selected == nil)
            Divider()
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                if let error = model.error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                Button("取消") { model.error = nil; model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("验证并另存…", action: submit).keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).disabled(selected == nil || (password.isEmpty && keyFile == nil))
            }.padding(16)
        }
        .frame(width: 545, height: 460).disabled(model.busy).interactiveDismissDisabled()
        .task(id: showAll) { await loadVersions() }
        .onChange(of: selectedID) {
            password = ""
            keyFile = nil
            keyOnly = false
            model.error = nil
        }
    }

    private func description(of backup: VaultBackup) -> String {
        let byteCount = backup.size.formatted(.byteCount(style: .file))
        switch backup.status {
        case .confirmed: return byteCount
        case .interrupted: return "提交待确认 · " + byteCount
        case .legacy: return "旧版备份 · " + byteCount
        case .external: return "所选文件 · " + byteCount
        }
    }

    private func loadVersions() async {
        loading = true
        loadError = nil
        let source = showAll ? nil : model.file
        do {
            let list = try await Task.detached(priority: .userInitiated) {
                try VaultBackups().versions(for: source)
            }.value
            guard !Task.isCancelled else { return }
            versions = list
            if selected == nil { selectedID = external?.id ?? list.first { $0.status != .interrupted }?.id ?? list.first?.id }
        } catch {
            guard !Task.isCancelled else { return }
            versions = []
            loadError = "无法读取自动备份目录。"
        }
        loading = false
    }

    private func chooseExternal() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "kdbx") ?? .data]
        panel.directoryURL = LibraryModel.defaultVaultDirectory()
        panel.prompt = "选择备份"
        if panel.runModal() == .OK, let file = panel.url {
            do {
                let choice = try VaultBackup.external(file)
                external = choice
                selectedID = choice.id
                model.error = nil
            } catch { model.error = error.localizedDescription }
        }
    }

    private func chooseKeyFile() {
        let panel = NSOpenPanel()
        panel.prompt = "选择密钥文件"
        if panel.runModal() == .OK { keyFile = panel.url }
    }

    private func submit() {
        guard let selected, !password.isEmpty || keyFile != nil else { return }
        if model.restoreBackup(selected, password: keyOnly ? nil : password, keyFile: keyFile) { password = "" }
    }
}
