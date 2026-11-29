import AppKit
import SwiftUI

struct GateView: View {
    private enum PasswordField: Hashable { case primary, confirmation }
    @Bindable var model: LibraryModel
    @State private var password = ""
    @State private var confirm = ""
    @State private var keyFile: URL?
    @State private var keyOnly = false
    @State private var revealedFields: Set<PasswordField> = []

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            HarborMark(size: model.file == nil ? 78 : 59)
                .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
                .padding(.bottom, 18)
            if let file = model.file {
                Text(model.creating ? "创建密码库" : "解锁密码库").font(.largeTitle.bold())
                Label(file.lastPathComponent, systemImage: "doc").font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).help(file.path).padding(.top, 6).padding(.bottom, 19)
                credentials.frame(width: 306)
            } else {
                Text("钥港").font(.system(size: 36, weight: .bold))
                Text("在 Mac 上管理你的 KeePass 密码库。").font(.body).foregroundStyle(.secondary).padding(.top, 7)
                HStack(spacing: 10) {
                    Button("新建密码库…", action: model.createFile).controlSize(.large)
                    Button("打开密码库…", action: model.openFile).buttonStyle(.borderedProminent)
                        .controlSize(.large).keyboardShortcut(.defaultAction)
                }.padding(.top, 24)
                if !model.recentFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("最近打开").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Button("清除列表", action: model.clearRecents).font(.caption).buttonStyle(.link)
                        }
                        ForEach(model.recentFiles.prefix(3), id: \.self) { url in
                            HStack {
                                Button { model.choose(url) } label: {
                                    HStack {
                                        Image(systemName: "doc.badge.clock").foregroundStyle(.secondary)
                                        Text(url.lastPathComponent).lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).help(url.path)
                                if model.hasTouchID(for: url) {
                                    Button { model.unlockRecentWithTouchID(url) } label: { Image(systemName: "touchid") }
                                        .buttonStyle(.borderless).accessibilityLabel("用 Touch ID 解锁 \(url.lastPathComponent)")
                                        .help("用 Touch ID 解锁")
                                }
                            }
                        }
                    }.frame(width: 285).padding(.top, 28)
                }
                if let error = model.error { Text(error).foregroundStyle(.red).font(.callout).padding(.top, 12) }
            }
            Spacer(minLength: 20)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            Button(action: model.showRecovery) { Label("从备份恢复…", systemImage: "clock.arrow.circlepath") }
                .buttonStyle(.link).disabled(model.busy).padding(.bottom, 20)
        }
        .navigationTitle("钥港")
        .onChange(of: keyOnly) { revealedFields.removeAll() }
    }

    @ViewBuilder private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.touchIDEnrolled && !model.creating && keyFile == nil {
                HStack {
                    Button(action: model.unlockWithTouchID) { Label("使用 Touch ID 解锁", systemImage: "touchid") }
                        .disabled(model.busy)
                    Spacer()
                    Button("停用", action: model.manageTouchID).buttonStyle(.link).help("停用此库的 Touch ID")
                }
            }
            if !keyOnly {
                passwordInput("主密码", text: $password, field: .primary)
                if model.creating { passwordInput("确认主密码", text: $confirm, field: .confirmation) }
            }
            HStack {
                Button {
                    let panel = NSOpenPanel()
                    panel.prompt = "选择密钥文件"
                    if panel.runModal() == .OK { keyFile = panel.url }
                } label: {
                    Label(keyFile?.lastPathComponent ?? "添加密钥文件…", systemImage: "doc.badge.gearshape")
                        .lineLimit(1)
                }.buttonStyle(.link)
                if keyFile != nil {
                    Spacer()
                    Button { keyFile = nil; keyOnly = false } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("移除密钥文件")
                }
            }
            if keyFile != nil { Toggle("仅使用密钥文件", isOn: $keyOnly) }
            if model.touchIDAvailable && !model.touchIDEnrolled && !model.creating && keyFile == nil {
                Toggle("下次用 Touch ID 解锁此库", isOn: $model.enrollOnUnlock)
                    .help("用主密码解锁一次后，仅此 Mac 的已登记指纹可用于快速解锁。")
            }
            if model.creating && !keyOnly && !confirm.isEmpty && !passwordsMatch {
                Text("两次输入的主密码不同。").foregroundStyle(.red).font(.callout)
            }
            if let error = model.error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Button(action: submit) {
                HStack {
                    if model.busy { ProgressView().controlSize(.small) }
                    Text(model.creating ? "创建并打开" : "解锁")
                }.frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                .disabled(!valid || model.busy)
            Button("选择其他密码库…") { model.lock(); model.file = nil }
                .buttonStyle(.link).frame(maxWidth: .infinity).padding(.top, 3)
        }
        .textFieldStyle(.roundedBorder).controlSize(.large)
        .disabled(model.busy)
    }

    private func passwordInput(_ title: String, text: Binding<String>, field: PasswordField) -> some View {
        let visible = revealedFields.contains(field)
        let action = visible ? "隐藏" + title : "显示" + title
        return HStack(spacing: 6) {
            MasterPasswordInput(title: title, text: text, revealed: visible, primary: field == .primary,
                                contentType: model.creating ? .newPassword : .password, submit: submit)

            Button {
                if visible { revealedFields.remove(field) }
                else { revealedFields.insert(field) }
            } label: {
                Image(systemName: visible ? "eye.slash" : "eye")
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(action)
            .accessibilityLabel(action)
        }
    }

    private var valid: Bool {
        if keyOnly { return keyFile != nil }
        return !model.creating || (!password.isEmpty && passwordsMatch)
    }
    private var passwordsMatch: Bool { password.utf8.elementsEqual(confirm.utf8) }
    private func submit() {
        guard valid, !model.busy else { return }
        model.unlock(password: keyOnly ? nil : password, keyFile: keyFile)
        revealedFields.removeAll()
        password = ""
        confirm = ""
    }
}
