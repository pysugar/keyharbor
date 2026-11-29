import KeyHarborKit
import SwiftUI

enum SyntaxColoredPassword {
    static func attributed(_ value: String) -> AttributedString {
        var result = AttributedString()
        for character in value {
            var segment = AttributedString(String(character))
            if character.isNumber {
                segment.foregroundColor = .blue
            } else if !character.isLetter && !character.isWhitespace {
                segment.foregroundColor = .orange
            } else {
                segment.foregroundColor = .primary
            }
            result.append(segment)
        }
        return result
    }
}

struct PasswordStrengthBadge: View {
    let strength: PasswordStrength

    private var label: String {
        switch strength {
        case .veryWeak: "极弱"
        case .weak: "较弱"
        case .fair: "一般"
        case .strong: "强"
        case .veryStrong: "很强"
        }
    }

    private var tint: Color {
        switch strength {
        case .veryWeak: .red
        case .weak: .orange
        case .fair: .yellow
        case .strong: .green
        case .veryStrong: .teal
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule()
                        .fill(index <= strength.rawValue ? tint : Color.secondary.opacity(0.22))
                        .frame(width: 14, height: 4)
                }
            }
            .accessibilityHidden(true)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("密码强度 \(label)")
    }
}

struct CountdownRing: View {
    let remaining: Int
    let period: Int

    private var progress: Double {
        let clamped = min(max(0, remaining), max(1, period))
        return Double(clamped) / Double(max(1, period))
    }

    private var tint: Color { remaining <= 5 ? .orange : .teal }

    var body: some View {
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(remaining)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(remaining <= 5 ? .orange : .secondary)
                .contentTransition(.numericText())
        }
        .frame(width: 26, height: 26)
        .animation(.linear(duration: 0.25), value: remaining)
        .accessibilityLabel("剩余 \(remaining) 秒")
    }
}

struct LargeTypeView: View {
    let title: String
    let value: String
    let copy: () -> Void
    let close: () -> Void
    @State private var copied = false

    private struct Chunk: Identifiable {
        let startIndex: Int
        let text: String
        var id: Int { startIndex }
    }

    private var chunks: [Chunk] {
        let characters = Array(value)
        return stride(from: 0, to: characters.count, by: 4).map { offset in
            let upper = min(offset + 4, characters.count)
            return Chunk(startIndex: offset + 1, text: String(characters[offset..<upper]))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.bold()).lineLimit(1)
                Text("共 \(value.count) 个字符 · 字母默认色 / 数字蓝色 / 符号橙色")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 140), spacing: 10)], spacing: 10) {
                    ForEach(chunks) { chunk in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(chunk.startIndex)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Text(SyntaxColoredPassword.attributed(chunk.text))
                                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary, lineWidth: 1) }
                    }
                }
                .padding(.vertical, 2)
            }
            Divider()
            HStack {
                Button(copied ? "已复制" : "复制密码") {
                    copy()
                    copied = true
                }
                Spacer()
                Button("完成", action: close)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 460, idealWidth: 540, minHeight: 260, idealHeight: 330)
    }
}

struct DetailToast: View {
    let message: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.callout.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.quaternary, lineWidth: 1) }
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .allowsHitTesting(false)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
