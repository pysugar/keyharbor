import SwiftUI
import KeyHarborKit

struct LibraryWindow: View {
    @Bindable var model: LibraryModel
    @FocusState private var searching: Bool
    @State private var visibility: NavigationSplitViewVisibility = .all

    var body: some View {
        Group {
            if let index = model.index {
                NavigationSplitView(columnVisibility: $visibility) {
                    sidebar(index)
                        .navigationSplitViewColumnWidth(min: 175, ideal: 210, max: 295)
                } content: {
                    entryList(index)
                        .navigationSplitViewColumnWidth(min: 230, ideal: 295, max: 480)
                } detail: {
                    VStack(spacing: 0) {
                        if model.backupNeedsAttention {
                            Label("自动备份待确认。请检查可用空间和备份目录权限。", systemImage: "externaldrive.badge.exclamationmark")
                                .font(.callout).foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(.bar)
                        }
                        if let reason = index.readOnlyReason {
                            HStack {
                                Image(systemName: "eye").foregroundStyle(.secondary)
                                Text(reason).font(.callout)
                                Spacer()
                                if index.canUpgrade { Button("另存副本…", action: model.upgradeCopy).disabled(model.busy) }
                            }.padding(12).background(.bar)
                        }
                        if let detail = model.detail {
                            EntryInspector(model: model, entry: detail, index: index).id(detail.row.id)
                        } else if index.entries.isEmpty && index.readOnlyReason == nil {
                            ContentUnavailableView {
                                Label("添加第一个条目", systemImage: "key")
                            } description: {
                                Text("在「\(index.name)」中保存一个网站或应用的登录信息。")
                            } actions: {
                                Button("新建条目…", action: model.newEntry).buttonStyle(.borderedProminent).disabled(!model.canEdit)
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ContentUnavailableView("未选择条目", systemImage: "rectangle.and.text.magnifyingglass",
                                                   description: Text("从列表选择条目以查看详细信息。"))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(minWidth: 295)
                    .navigationTitle(index.name)
                    .toolbar {
                        ToolbarItemGroup {
                            Button { model.newEntry() } label: { Label("新建条目", systemImage: "plus") }
                                .disabled(!model.canEdit).help("新建条目 (⌘N)")
                            Button { model.lock() } label: { Label("锁定密码库", systemImage: "lock") }
                                .help("锁定密码库 (⌘L)")
                        }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                GateView(model: model).id(model.gateID)
            }
        }
        .frame(minWidth: 800, minHeight: 530)
        .onDisappear { model.lock() }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .entry(let draft, let new, let tags): EntryEditor(model: model, draft: draft, isNew: new, focusTags: tags)
            case .group(let parent): GroupEditor(model: model, parent: parent)
            case .custom(let id, let field): CustomFieldEditor(model: model, entryID: id, field: field)
            case .history(let id, let versions): HistoryView(model: model, entryID: id, versions: versions)
            case .health(_, let session): PasswordHealthView(model: model, session: session)
            case .generator: PasswordGeneratorView(model: model, close: { model.sheet = nil })
            case .otp(let detail): OTPSetupView(model: model, detail: detail)
            case .recovery: VaultRecoveryView(model: model)
            }
        }
        .alert("操作未完成", isPresented: Binding(get: { model.index != nil && model.sheet == nil && model.error != nil },
                                            set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .onChange(of: model.searchRequest) { _, _ in searching = true }
    }

    private func sidebar(_ index: VaultIndex) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                HarborMark(size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(index.name).font(.headline).lineLimit(1)
                    Text("KDBX \(index.version)").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 16).padding(.vertical, 15)
            List(selection: $model.section) {
                Section("资料库") {
                    sideRow("所有条目", "square.grid.2x2", .accentColor, index.entries.filter { !$0.inTrash }.count)
                        .tag(LibrarySection.all)
                    sideRow("收藏", "star", .orange, index.entries.filter { $0.favorite && !$0.inTrash }.count)
                        .tag(LibrarySection.favorites)
                    sideRow("验证码", "timer", .teal, index.entries.filter { $0.hasOTP && !$0.inTrash }.count)
                        .tag(LibrarySection.codes)
                    sideRow("回收站", "trash", .secondary, index.entries.filter(\.inTrash).count)
                        .tag(LibrarySection.trash)
                    Button(action: model.showPasswordHealth) { Label("密码健康检查", systemImage: "checkmark.shield") }
                        .buttonStyle(.plain).disabled(model.busy)
                    Button(action: model.showGenerator) { Label("密码生成器", systemImage: "dice") }
                        .buttonStyle(.plain).disabled(model.busy)
                }
                Section("标签") {
                    ForEach(index.tags) { tag in
                        sideRow(tag.name, "tag", .secondary, tag.count).tag(LibrarySection.tag(tag.id))
                    }
                    if index.readOnlyReason == nil {
                        Button { model.editEntry(focusTags: true) } label: { Label("编辑条目标签…", systemImage: "tag.circle") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).disabled(!model.editableSelection)
                    } else if index.tags.isEmpty {
                        Text("暂无标签").font(.callout).foregroundStyle(.secondary)
                    }
                }
                Section("群组") {
                    ForEach(index.groups.filter { !$0.inTrash && $0.id != index.rootID }) { group in
                        Label(group.name, systemImage: "folder")
                            .padding(.leading, CGFloat(min(5, max(0, group.ancestors.count - 1))) * 10)
                            .lineLimit(1).help(group.path).tag(LibrarySection.group(group.id))
                    }
                    Button(action: model.newGroup) { Label("新建群组…", systemImage: "folder.badge.plus") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).disabled(!model.canEdit)
                }
            }
            .listStyle(.sidebar)
            Divider()
            HStack(spacing: 6) {
                Image(systemName: index.readOnlyReason == nil ? "internaldrive" : "eye")
                Text(index.readOnlyReason == nil ? "本地密码库" : "只读密码库")
                Spacer()
                Button(action: model.openFile) { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("打开其他密码库 (⌘O)").accessibilityLabel("打开其他密码库")
                    .disabled(model.busy || model.sheet != nil)
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private func sideRow(_ title: String, _ symbol: String, _ color: Color, _ count: Int) -> some View {
        Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(color) }.badge(count)
    }

    private func entryList(_ index: VaultIndex) -> some View {
        let entries = model.visibleEntries
        return VStack(spacing: 0) {
            HStack {
                Text(model.sectionTitle).font(.title2.bold()).lineLimit(1)
                Spacer()
                Menu {
                    Picker("排序", selection: $model.newestFirst) {
                        Text("按名称").tag(false)
                        Text("最近修改优先").tag(true)
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("条目排序").accessibilityLabel("条目排序")
            }.padding(.horizontal, 15).padding(.top, 13).padding(.bottom, 10)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索条目", text: $model.query).textFieldStyle(.plain).focused($searching)
                    .onExitCommand { model.query = ""; searching = false }
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 13).padding(.bottom, 12)
            Divider()
            if entries.isEmpty && model.section == .codes && model.query.isEmpty {
                ContentUnavailableView {
                    Label("还没有验证码", systemImage: "timer")
                } description: {
                    Text("在登录条目的「设置验证码」中添加服务提供的密钥或二维码。")
                } actions: {
                    if index.entries.contains(where: { !$0.inTrash }) {
                        Button("查看所有条目") { model.section = .all }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                VStack(spacing: 11) {
                    Image(systemName: model.query.isEmpty ? "tray" : "magnifyingglass").font(.title).foregroundStyle(.tertiary)
                    Text(model.query.isEmpty ? "暂无条目" : "没有匹配的条目").foregroundStyle(.secondary)
                    if !index.entries.isEmpty && model.query.isEmpty && model.section != .trash && index.readOnlyReason == nil {
                        Button("新建条目…", action: model.newEntry).buttonStyle(.link).disabled(!model.canEdit)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(entries, selection: $model.selection) { row in
                    HStack(spacing: 10) {
                        EntryAvatar(title: row.title, size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.title).font(.body.weight(.medium)).lineLimit(1)
                            Text(row.username.isEmpty ? (index.groups.first { $0.id == row.groupID }?.name ?? "") : row.username)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if row.favorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange) }
                    }.padding(.vertical, 3).tag(row.id)
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Text("\(entries.count) 个条目")
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                else if let message = model.feedback { Text(message).lineLimit(1).accessibilityAddTraits(.updatesFrequently) }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).frame(height: 34)
        }
    }
}

struct HarborMark: View {
    let size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.49, blue: 0.54),
                                              Color(red: 0.05, green: 0.23, blue: 0.33)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: size * 0.17, style: .continuous)
                .strokeBorder(.white.opacity(0.23), lineWidth: max(1, size * 0.014)).padding(size * 0.09)
            Image(systemName: "key.horizontal.fill").font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(.white).rotationEffect(.degrees(-36))
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct EntryAvatar: View {
    let title: String
    let size: CGFloat
    private var tint: Color {
        let colors: [Color] = [.teal, .indigo, .purple, .blue, .orange, .green]
        return colors[title.utf8.reduce(0) { ($0 * 31 + Int($1)) % colors.count }]
    }
    var body: some View {
        Text(String(title.prefix(1)).uppercased())
            .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
            .foregroundStyle(tint).frame(width: size, height: size)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
            .accessibilityHidden(true)
    }
}
