import AppKit
import SwiftUI
import KeyHarborKit

struct EntryInspector: View {
    @Bindable var model: LibraryModel
    let entry: EntryDetail
    let index: VaultIndex
    @State private var confirmRecycle = false
    @State private var showOTP = false
    private var group: VaultGroup? { index.groups.first { $0.id == entry.row.groupID } }
    private var extraFields: [VaultField] {
        entry.fields.filter { !["Title", "UserName", "Password", "URL", "Notes"].contains($0.key)
            && !(entry.row.hasOTP && TimeCode.configurationFields.contains($0.key)) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 13) {
                    EntryAvatar(title: entry.row.title, size: 52)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.row.title).font(.system(size: 24, weight: .semibold)).textSelection(.enabled)
                        Label(group?.path ?? "", systemImage: "folder").font(.callout).foregroundStyle(.secondary).lineLimit(2)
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
                        Spacer()
                        if index.canRecycle && index.readOnlyReason == nil {
                            Button { confirmRecycle = true } label: { Image(systemName: "trash") }
                                .disabled(!model.editableSelection).help("移到回收站").accessibilityLabel("移到回收站")
                        }
                        Menu {
                            Button("添加自定义字段…") { model.customField() }
                            Button("添加附件…", action: model.addAttachment)
                        } label: { Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                            .menuIndicator(.hidden).fixedSize().disabled(!model.editableSelection).help("更多操作")
                    }
                }.buttonStyle(.bordered)
                fieldSection("登录信息") {
                    if let title = entry.field("Title"), title.concealed { fieldRow("标题", title) }
                    if let field = entry.field("UserName") { fieldRow("用户名", field) }
                    if let field = entry.field("Password") { fieldRow("密码", field) }
                    if let field = entry.field("URL") { fieldRow("网址", field, allowOpen: true) }
                }
                if entry.row.hasOTP || model.editableSelection {
                    fieldSection("一次性验证码") {
                        if entry.row.hasOTP {
                            HStack {
                                if showOTP {
                                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                                        if let code = entry.timeCode(at: tick.date) {
                                            HStack {
                                                Text(code.value).font(.title2.monospacedDigit())
                                                Text("\(code.remaining) 秒").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                            }
                                        } else { Text("此验证码格式暂不支持").font(.callout) }
                                    }
                                } else { Text("••••••").font(.title2.monospacedDigit()).accessibilityLabel("验证码已隐藏") }
                                Spacer()
                                iconButton(showOTP ? "隐藏验证码" : "显示验证码", showOTP ? "eye.slash" : "eye") { showOTP.toggle() }
                                iconButton("复制验证码", "doc.on.doc") { model.copyOTP() }
                                if model.editableSelection { iconButton("编辑验证码", "pencil", model.configureOTP) }
                            }.padding(12)
                        } else { Button("设置验证码…", action: model.configureOTP).buttonStyle(.link).padding(12) }
                    }
                }
                if let notes = entry.field("Notes"), notes.concealed || !notes.reveal().isEmpty {
                    fieldSection("备注") { fieldRow("备注", notes, multiline: true) }
                }
                if !extraFields.isEmpty {
                    fieldSection("自定义字段") {
                        ForEach(extraFields) { field in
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
                        ForEach(entry.attachments, id: \.self) { name in
                            HStack {
                                Label(name, systemImage: "paperclip").lineLimit(1)
                                Spacer()
                                iconButton("导出附件", "square.and.arrow.down") { model.exportAttachment(name) }
                            }.padding(12)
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
                    if let date = entry.expiry { Text("到期时间 \(date.formatted(date: .abbreviated, time: .shortened))") }
                    if entry.historyCount > 0 {
                        Button("查看 \(entry.historyCount) 个历史版本", action: model.showHistory).buttonStyle(.link)
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }.padding(24).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("将此条目移到回收站？", isPresented: $confirmRecycle) {
            Button("取消", role: .cancel) {}
            Button("移到回收站", role: .destructive) { model.save(.recycle(entry.row.id)) }
        } message: { Text("可以在回收站中恢复「\(entry.row.title)」。") }
    }

    private func fieldSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary, lineWidth: 1) }
        }
    }

    private func fieldRow(_ label: String, _ field: VaultField, allowOpen: Bool = false, multiline: Bool = false) -> some View {
        InspectorField(label: label, field: field, allowOpen: allowOpen, multiline: multiline) { model.copy(field) }
    }
}

struct InspectorField: View {
    let label: String
    let field: VaultField
    let allowOpen: Bool
    let multiline: Bool
    let copy: () -> Void
    @State private var revealed = false

    var body: some View {
        let hidden = field.concealed && !revealed
        let value = hidden ? "••••••••" : field.reveal()
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if !multiline { Text(label).font(.caption).foregroundStyle(.secondary) }
                let display = Text(value.isEmpty ? "未填写" : value)
                    .font(field.key == "Password" && !hidden ? .body.monospaced() : .body)
                    .foregroundStyle(value.isEmpty ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(hidden ? "\(label)已隐藏" : value)
                if field.concealed { display } else { display.textSelection(.enabled) }
            }
            Spacer(minLength: 4)
            if allowOpen && !hidden, let url = URL(string: value), let scheme = url.scheme?.lowercased(),
               ["http", "https"].contains(scheme), url.host != nil {
                iconButton("在浏览器中打开", "arrow.up.right.square") { NSWorkspace.shared.open(url) }
            }
            if field.concealed { iconButton(revealed ? "隐藏\(label)" : "显示\(label)", revealed ? "eye.slash" : "eye") { revealed.toggle() } }
            iconButton("复制\(label)", "doc.on.doc", copy)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
    }
}

@MainActor
private func iconButton(_ label: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).frame(width: 19, height: 22) }
        .buttonStyle(.borderless).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
}
