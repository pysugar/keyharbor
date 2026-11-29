import SwiftUI
import KeyHarborKit

struct EntryEditor: View {
    @Bindable var model: LibraryModel
    @State private var draft: EntryDraft
    @State private var password: PasswordText
    @State private var tags: String
    @State private var showPassword = false
    @State private var generator = false
    private enum Input { case title, tags }
    private struct PasswordText: Equatable {
        var value: String
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.value.utf8.elementsEqual(rhs.value.utf8) }
    }
    @FocusState private var focused: Input?
    let isNew: Bool
    let focusTags: Bool

    init(model: LibraryModel, draft: EntryDraft, isNew: Bool, focusTags: Bool = false) {
        self.model = model
        self.focusTags = focusTags
        var fields = draft
        fields.password = ""
        _draft = State(initialValue: fields)
        _password = State(initialValue: PasswordText(value: draft.password))
        _tags = State(initialValue: draft.tags.joined(separator: ", "))
        self.isNew = isNew
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isNew ? "新建条目" : "编辑条目").font(.title2.bold())
                Spacer()
            }.padding(.horizontal, 23).padding(.vertical, 17)
            Divider()
            Form {
                Section {
                    TextField("标题", text: $draft.title, prompt: Text("服务或账户名称")).focused($focused, equals: .title)
                    Picker("群组", selection: $draft.groupID) {
                        ForEach(model.index?.groups.filter { !$0.inTrash } ?? []) { group in Text(group.path).tag(group.id) }
                    }
                }
                Section("登录信息") {
                    TextField("用户名", text: $draft.username)
                    LabeledContent("密码") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                MasterPasswordInput(title: "密码", text: $password.value, revealed: showPassword,
                                                    primary: false, contentType: .newPassword, submit: save)
                                Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                                    .buttonStyle(.borderless).help("显示或隐藏密码").accessibilityLabel("显示或隐藏密码")
                                Button { generator.toggle() } label: { Label("生成…", systemImage: "dice") }
                                    .buttonStyle(.borderless).help("生成密码").accessibilityLabel("生成密码")
                                    .popover(isPresented: $generator, arrowEdge: .bottom) {
                                        PasswordGeneratorView(model: model, use: { password.value = $0; generator = false },
                                                              close: { generator = false })
                                    }
                            }
                            if !password.value.isEmpty, let strength = PasswordStrength.evaluate(password.value) {
                                PasswordStrengthBadge(strength: strength)
                            }
                        }
                    }
                    TextField("网址", text: $draft.website, prompt: Text("https://"))
                    Toggle("设置到期时间", isOn: Binding(get: { draft.expiry != nil }, set: { enabled in
                        draft.expiry = enabled ? Calendar.current.date(byAdding: .day, value: 30, to: .now) : nil
                    }))
                    if let expiry = draft.expiry {
                        DatePicker("到期时间", selection: Binding(get: { draft.expiry ?? expiry }, set: { draft.expiry = $0 }),
                                   displayedComponents: [.date, .hourAndMinute])
                    }
                }
                Section {
                    TextField("标签", text: $tags, prompt: Text("用逗号分隔")).focused($focused, equals: .tags)
                    let selectedTags = Set(VaultTag.parse(tags).map(VaultTag.key))
                    let choices = (model.index?.tags ?? []).filter { !selectedTags.contains($0.id) }
                    if !choices.isEmpty {
                        Menu("添加已有标签") {
                            ForEach(choices) { tag in Button(tag.name) { tags = (VaultTag.parse(tags) + [tag.name]).joined(separator: ", ") } }
                        }.fixedSize()
                    }
                    LabeledContent("备注") {
                        TextEditor(text: $draft.notes).font(.body).frame(minHeight: 52)
                            .scrollContentBackground(.hidden).accessibilityLabel("备注")
                    }
                }
            }.formStyle(.grouped)
            EditorFooter(model: model, valid: valid, submit: save)
        }
        .frame(width: 475, height: 485)
        .onAppear { focused = focusTags ? .tags : .title }.interactiveDismissDisabled()
    }

    private var valid: Bool { !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func save() {
        guard valid, !model.busy else { return }
        var change = draft
        if tags != change.tags.joined(separator: ", ") { change.tags = VaultTag.parse(tags) }
        change.password = password.value
        model.save(isNew ? .add(change) : .edit(change))
    }
}

struct GroupEditor: View {
    @Bindable var model: LibraryModel
    @State private var name = ""
    @State private var location: UUID
    init(model: LibraryModel, parent: UUID) {
        self.model = model
        _location = State(initialValue: parent)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("新建群组").font(.title2.bold()).padding()
            Form {
                TextField("名称", text: $name)
                Picker("上级群组", selection: $location) {
                    ForEach(model.index?.groups.filter { !$0.inTrash } ?? []) { group in Text(group.path).tag(group.id) }
                }
            }.formStyle(.grouped)
            EditorFooter(model: model, valid: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                model.save(.addGroup(id: UUID(), parent: location, name: name))
            }
        }.frame(width: 390, height: 230).interactiveDismissDisabled()
    }
}

struct EditorFooter: View {
    let model: LibraryModel
    let valid: Bool
    let submit: () -> Void
    var body: some View {
        Divider()
        HStack {
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Spacer()
            Button("取消") { model.error = nil; model.sheet = nil }.keyboardShortcut(.cancelAction)
            Button("保存", action: submit).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
        }.padding(.horizontal, 18).padding(.vertical, 12).disabled(model.busy)
    }
}
