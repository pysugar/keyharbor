import KeyHarborKit
import SwiftUI

struct PasswordGeneratorView: View {
    let model: LibraryModel
    var use: ((String) -> Void)?
    let close: () -> Void
    @State private var recipe = PasswordRecipe()
    @State private var candidate: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("密码生成器").font(.title2.bold())
            Picker("类型", selection: $recipe.style) {
                Text("随机密码").tag(PasswordStyle.random)
                Text("易记口令").tag(PasswordStyle.passphrase)
                Text("PIN 码").tag(PasswordStyle.pin)
            }.pickerStyle(.segmented).labelsHidden()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Group {
                        if let candidate {
                            Text(SyntaxColoredPassword.attributed(candidate))
                        } else {
                            Text(recipe.style == .random ? "请至少选择一类字符" : "无法读取口令词表")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(.title3, design: .monospaced))
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    Button { regenerate() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).help("重新生成").accessibilityLabel("重新生成")
                }
                if let candidate, let strength = PasswordStrength.evaluate(candidate) {
                    PasswordStrengthBadge(strength: strength)
                }
            }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            switch recipe.style {
            case .random:
                Stepper("长度　\(recipe.length) 位", value: $recipe.length, in: 8...128)
                HStack {
                    Toggle("大写", isOn: $recipe.uppercase)
                    Toggle("小写", isOn: $recipe.lowercase)
                    Toggle("数字", isOn: $recipe.digits)
                    Toggle("符号", isOn: $recipe.symbols)
                }
                Toggle("排除易混淆字符（如 O 和 0）", isOn: $recipe.avoidLookalikes)
            case .passphrase:
                Stepper("单词数　\(recipe.words)", value: $recipe.words, in: 4...10)
                Picker("分隔符", selection: $recipe.separator) {
                    Text("连字符").tag("-"); Text("空格").tag(" "); Text("句点").tag(".")
                }.fixedSize()
            case .pin:
                Stepper("位数　\(recipe.pinLength)", value: $recipe.pinLength, in: 4...12)
            }
            Divider()
            HStack {
                Button("关闭", action: close).keyboardShortcut(.cancelAction)
                Spacer()
                Button(copied ? "已复制" : "复制") {
                    if let candidate { copied = model.copyGenerated(candidate) }
                }.disabled(candidate == nil)
                if let use {
                    Button("使用此密码") { if let candidate { use(candidate) } }
                        .buttonStyle(.borderedProminent).disabled(candidate == nil)
                }
            }
        }
        .padding(20).frame(width: 370)
        .onChange(of: recipe, initial: true) { regenerate() }
    }

    private func regenerate() {
        copied = false
        candidate = PasswordGenerator.generate(recipe)
    }
}
