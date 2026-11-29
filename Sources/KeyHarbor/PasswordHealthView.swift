import KeyHarborKit
import SwiftUI

private extension PasswordIssue {
    var title: String {
        switch self {
        case .reused: "重复密码"
        case .weak: "弱密码"
        case .expired: "已过期"
        }
    }
}

struct PasswordHealthView: View {
    let model: LibraryModel
    let session: VaultSession
    @State private var report: [UUID: Set<PasswordIssue>]?
    @State private var filter: PasswordIssue?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("密码健康检查").font(.title2.bold())
                Text("仅在此 Mac 上检查当前密码库。").font(.callout).foregroundStyle(.secondary)
            }.padding(20)
            if let report {
                Picker("筛选问题", selection: $filter) {
                    Text("全部 \(report.count)").tag(nil as PasswordIssue?)
                    ForEach(PasswordIssue.allCases, id: \.self) { issue in
                        let count = report.values.filter { $0.contains(issue) }.count
                        Text("\(issue.title) \(count)").tag(Optional(issue))
                    }
                }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.bottom, 14)
                Divider()
                findings(report)
            } else {
                ProgressView("正在检查…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Spacer()
                Button("完成") { model.sheet = nil }.keyboardShortcut(.cancelAction)
            }.padding(14)
        }
        .frame(width: 560, height: 400)
        .task { report = try? await session.passwordIssues() }
    }

    @ViewBuilder private func findings(_ report: [UUID: Set<PasswordIssue>]) -> some View {
        let rows = (model.index?.entries ?? []).filter { row in
            guard let issues = report[row.id] else { return false }
            return filter.map(issues.contains) ?? true
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if rows.isEmpty {
            ContentUnavailableView(filter.map { "未发现\($0.title)条目" } ?? "未发现需要处理的条目",
                                   systemImage: "checkmark.shield")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(rows) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.title).font(.headline).lineLimit(1)
                        if !row.username.isEmpty { Text(row.username).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    let issues = report[row.id] ?? []
                    Text(PasswordIssue.allCases.filter(issues.contains).map(\.title).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    Button("查看条目") { model.showHealthEntry(row) }
                        .buttonStyle(.borderless).accessibilityLabel("查看条目 \(row.title)")
                }.padding(.vertical, 4)
            }.listStyle(.inset)
        }
    }
}
