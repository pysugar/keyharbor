import AppKit
import KeyHarborKit
import SwiftUI

struct EntryInspector: View {
    @Bindable var model: LibraryModel
    let entry: EntryDetail
    let index: VaultIndex
    @State private var confirmRecycle = false
    @State private var showOTP = true
    @State private var hoveredOTP = false
    @State private var copiedOTP = false
    @State private var otpResetTask: Task<Void, Never>?

    private var group: VaultGroup? { index.groupByID[entry.row.groupID] }
    private var openableURL: URL? {
        entry.row.openableURL ?? entry.field("URL").flatMap { EntryRow.parseOpenableURL($0.reveal()) }
    }
    private var isExpired: Bool { entry.expiry.map { $0 <= .now } == true }
    private var extraFields: [VaultField] {
        entry.fields.filter { !["Title", "UserName", "Password", "URL", "Notes"].contains($0.key)
            && !(entry.row.hasOTP && TimeCode.configurationFields.contains($0.key)) }
    }
    private var loginFields: [(id: String, label: String, field: VaultField, allowOpen: Bool)] {
        var rows: [(String, String, VaultField, Bool)] = []
        if let title = entry.field("Title"), title.concealed { rows.append(("Title", "标题", title, false)) }
        if let user = entry.field("UserName") { rows.append(("UserName", "用户名", user, false)) }
        if let password = entry.field("Password") { rows.append(("Password", "密码", password, false)) }
        if let url = entry.field("URL") { rows.append(("URL", "网址", url, true)) }
        return rows
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 13) {
                    EntryAvatar(title: entry.row.title, size: 52)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.row.title).font(.system(size: 24, weight: .semibold)).textSelection(.enabled)
                        HStack(spacing: 8) {
                            Label(group?.path ?? "", systemImage: "folder").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            if isExpired {
                                Text("已过期")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.red)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(.red.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                    Spacer(minLength: 2)
                }
                HStack(spacing: 10) {
                    if entry.row.inTrash {
                        Button { model.save(.restore(entry.row.id)) } label: { Label("恢复条目", systemImage: "arrow.uturn.backward") }
                            .disabled(!model.canEdit)
                    } else {
                        Button(action: model.editEntry) { Label("编辑", systemImage: "pencil") }.disabled(!model.editableSelection)
                        Button { model.save(.favorite(entry.row.id)) } label: {
                            Label(entry.row.favorite ? "已收藏" : "收藏", systemImage: entry.row.favorite ? "star.fill" : "star")
                        }.disabled(!model.editableSelection)
                        if let url = openableURL {
                            Button { NSWorkspace.shared.open(url) } label: { Label("打开网址", systemImage: "arrow.up.right.square") }
                        }
                        Spacer()
                        if index.canRecycle && index.readOnlyReason == nil {
                            Button { confirmRecycle = true } label: { Image(systemName: "trash") }
                                .disabled(!model.editableSelection).help("移到回收站").accessibilityLabel("移到回收站")
                        }
                        Menu {
                            if let password = entry.field("Password") {
                                Button("大字显示密码…") { model.showLargeType(title: entry.row.title, value: password.reveal()) }
                                Divider()
                            }
                            Button("添加自定义字段…") { model.customField() }.disabled(!model.editableSelection)
                            Button("添加附件…", action: model.addAttachment).disabled(!model.editableSelection)
                            if entry.historyCount > 0 {
                                Divider()
                                Button("查看历史版本 (\(entry.historyCount))…", action: model.showHistory)
                            }
                        } label: { Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                            .menuIndicator(.hidden).fixedSize().help("更多操作")
                    }
                }.buttonStyle(.bordered)
                if !loginFields.isEmpty {
                    fieldSection("登录信息") {
                        ForEach(Array(loginFields.enumerated()), id: \.element.id) { offset, item in
                            if offset > 0 { Divider().padding(.leading, 14) }
                            fieldRow(item.label, item.field, allowOpen: item.allowOpen,
                                     onLargeType: item.field.key == "Password"
                                        ? { model.showLargeType(title: entry.row.title, value: $0) }
                                        : nil)
                        }
                    }
                }
                if entry.row.hasOTP || model.editableSelection {
                    fieldSection("一次性验证码") {
                        if entry.row.hasOTP {
                            HStack(spacing: 12) {
                                if showOTP {
                                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                                        if let code = entry.timeCode(at: tick.date) {
                                            HStack(spacing: 12) {
                                                Text(code.formattedValue)
                                                    .font(.title2.weight(.semibold).monospacedDigit())
                                                    .contentTransition(.numericText())
                                                CountdownRing(remaining: code.remaining, period: code.period)
                                            }
                                        } else {
                                            Text("此验证码格式暂不支持").font(.callout)
                                        }
                                    }
                                } else {
                                    Text("••• •••").font(.title2.weight(.semibold).monospacedDigit())
                                        .accessibilityLabel("验证码已隐藏")
                                }
                                Spacer()
                                iconButton(showOTP ? "隐藏验证码" : "显示验证码", showOTP ? "eye.slash" : "eye") { showOTP.toggle() }
                                copyButton(copied: copiedOTP, label: "复制验证码", action: triggerCopyOTP)
                                if model.editableSelection { iconButton("编辑验证码", "pencil", model.configureOTP) }
                            }
                            .padding(.horizontal, 13).padding(.vertical, 11)
                            .background(hoveredOTP ? Color.primary.opacity(0.045) : Color.clear)
                            .contentShape(Rectangle())
                            .onHover { hoveredOTP = $0 }
                            .onTapGesture { triggerCopyOTP() }
                        } else {
                            Button("设置验证码…", action: model.configureOTP).buttonStyle(.link).padding(12)
                        }
                    }
                }
                if let notes = entry.field("Notes"), notes.concealed || !notes.reveal().isEmpty {
                    fieldSection("备注") { fieldRow("备注", notes, multiline: true) }
                }
                if !extraFields.isEmpty {
                    fieldSection("自定义字段") {
                        ForEach(Array(extraFields.enumerated()), id: \.element.id) { offset, field in
                            if offset > 0 { Divider().padding(.leading, 14) }
                            HStack(spacing: 0) {
                                fieldRow(field.key, field)
                                if model.editableSelection {
                                    iconButton("编辑\(field.key)", "pencil") { model.customField(field) }.padding(.trailing, 12)
                                }
                            }
                        }
                    }
                }
                if !entry.attachments.isEmpty {
                    fieldSection("附件") {
                        ForEach(Array(entry.attachments.enumerated()), id: \.element) { offset, name in
                            if offset > 0 { Divider().padding(.leading, 14) }
                            HStack {
                                Label(name, systemImage: "paperclip").lineLimit(1)
                                Spacer()
                                iconButton("导出附件", "square.and.arrow.down") { model.exportAttachment(name) }
                            }.padding(.horizontal, 13).padding(.vertical, 10)
                        }
                    }
                }
                let tags = VaultTag.names(entry.row.tags).filter { VaultTag.key($0) != "favorite" }
                if !entry.row.inTrash && !tags.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(tags, id: \.self) { name in
                                Button { model.query = ""; model.section = .tag(VaultTag.key(name)) } label: {
                                    Label(name, systemImage: "tag")
                                }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let date = entry.row.modified { Text("修改于 \(date.formatted(date: .abbreviated, time: .shortened))") }
                    if let date = entry.expiry {
                        Text("到期时间 \(date.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(isExpired ? .red : .secondary)
                    }
                    if entry.historyCount > 0 {
                        Button("查看 \(entry.historyCount) 个历史版本", action: model.showHistory).buttonStyle(.link)
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }.padding(24).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onDisappear { otpResetTask?.cancel() }
        .alert("将此条目移到回收站？", isPresented: $confirmRecycle) {
            Button("取消", role: .cancel) {}
            Button("移到回收站", role: .destructive) { model.save(.recycle(entry.row.id)) }
        } message: { Text("可以在回收站中恢复「\(entry.row.title)」。") }
    }

    private func triggerCopyOTP() {
        model.copyOTP()
        otpResetTask?.cancel()
        copiedOTP = true
        otpResetTask = Task {
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            copiedOTP = false
        }
    }

    private func fieldSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary, lineWidth: 1) }
        }
    }

    private func fieldRow(_ label: String, _ field: VaultField, allowOpen: Bool = false, multiline: Bool = false,
                          onLargeType: ((String) -> Void)? = nil) -> some View {
        InspectorField(label: label, field: field, allowOpen: allowOpen, multiline: multiline, onLargeType: onLargeType) {
            model.copy(field)
        }
    }
}

struct InspectorField: View {
    let label: String
    let field: VaultField
    let allowOpen: Bool
    let multiline: Bool
    var onLargeType: ((String) -> Void)? = nil
    let copy: () -> Void
    @State private var revealed = false
    @State private var hovered = false
    @State private var justCopied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let hidden = field.concealed && !revealed
        let value = hidden ? "••••••••" : field.reveal()
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if !multiline { Text(label).font(.caption).foregroundStyle(.secondary) }
                let textView: Text = if field.key == "Password" && !hidden && !value.isEmpty {
                    Text(SyntaxColoredPassword.attributed(value)).font(.body.monospaced())
                } else {
                    Text(value.isEmpty ? "未填写" : value)
                        .font(field.key == "Password" && !hidden ? .body.monospaced() : .body)
                        .foregroundStyle(value.isEmpty ? .secondary : .primary)
                }
                let display = textView
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(hidden ? "\(label)已隐藏" : value)
                if field.concealed { display } else { display.textSelection(.enabled) }
                if field.key == "Password", let strength = field.passwordStrength() {
                    PasswordStrengthBadge(strength: strength)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 4)
            if allowOpen && !hidden, let url = EntryRow.parseOpenableURL(value) {
                iconButton("在浏览器中打开", "arrow.up.right.square") { NSWorkspace.shared.open(url) }
            }
            if let onLargeType {
                iconButton("大字显示", "textformat.size") { onLargeType(field.reveal()) }
            }
            if field.concealed {
                iconButton(revealed ? "隐藏\(label)" : "显示\(label)", revealed ? "eye.slash" : "eye") { revealed.toggle() }
            }
            copyButton(copied: justCopied, label: "复制\(label)", action: triggerCopy)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(hovered ? Color.primary.opacity(0.045) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { triggerCopy() }
        .onDisappear { resetTask?.cancel() }
    }

    private func triggerCopy() {
        copy()
        resetTask?.cancel()
        justCopied = true
        resetTask = Task {
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            justCopied = false
        }
    }
}

@MainActor
private func copyButton(copied: Bool, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: copied ? "checkmark" : "doc.on.doc")
            .frame(width: 19, height: 22)
            .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            .contentTransition(.symbolEffect(.replace))
    }
    .buttonStyle(.borderless)
    .help(copied ? "已复制" : label)
    .accessibilityLabel(copied ? "已复制" : label)
}

@MainActor
private func iconButton(_ label: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).frame(width: 19, height: 22) }
        .buttonStyle(.borderless).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
}
