import SwiftUI
import KeyHarborKit

struct CustomFieldEditor: View {
    let model: LibraryModel
    let entryID: UUID
    let original: String?
    @State private var name: String
    @State private var value: String
    @State private var protected: Bool

    init(model: LibraryModel, entryID: UUID, field: VaultField?) {
        self.model = model
        self.entryID = entryID
        original = field?.key
        _name = State(initialValue: field?.key ?? "")
        _value = State(initialValue: field?.reveal() ?? "")
        _protected = State(initialValue: field?.concealed ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("自定义字段").font(.title2.bold()).padding()
            Form {
                TextField("名称", text: $name)
                if protected {
                    SecureField("内容", text: $value)
                } else { TextField("内容", text: $value) }
                Toggle("隐藏字段内容", isOn: $protected)
            }.formStyle(.grouped)
            EditorFooter(model: model, valid: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                model.save(.field(entry: entryID, original: original, key: name, value: value, protected: protected))
            }
        }.frame(width: 415, height: 260).interactiveDismissDisabled()
    }

}

struct HistoryView: View {
    let model: LibraryModel
    let entryID: UUID
    let versions: [EntryDetail]
    @State private var requestedVersion: Int?
    @State private var selected: Int
    init(model: LibraryModel, entryID: UUID, versions: [EntryDetail]) {
        self.model = model
        self.entryID = entryID
        self.versions = versions
        _selected = State(initialValue: max(0, versions.count - 1))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("历史版本").font(.title2.bold())
            if versions.indices.contains(selected) {
                Picker("版本", selection: $selected) {
                    ForEach(versions.indices.reversed(), id: \.self) { i in
                        Text("#\(i + 1)　\(versions[i].row.modified?.formatted() ?? "时间未知")").tag(i)
                    }
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(versions[selected].fields) { field in
                            InspectorField(label: field.key, field: field, allowOpen: false, multiline: false) { model.copy(field) }
                        }
                    }.id(selected).background(.background, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("恢复此版本…") { requestedVersion = selected }
                    .disabled(model.index?.readOnlyReason != nil || model.detail?.row.inTrash != false || versions.isEmpty || model.busy)
                Spacer()
                Button("完成") { model.error = nil; model.sheet = nil }.keyboardShortcut(.cancelAction).disabled(model.busy)
            }
        }.padding(20).frame(width: 435, height: 425)
        .alert("恢复所选版本？", isPresented: Binding(get: { requestedVersion != nil }, set: { if !$0 { requestedVersion = nil } })) {
            Button("取消", role: .cancel) {}
            Button("恢复") { model.save(.restoreVersion(entry: entryID, version: selected)) }
        } message: { Text("当前内容会保存在历史记录中。") }
    }
}
