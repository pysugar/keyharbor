import AppKit
import KeyHarborKit
import SwiftUI
import UniformTypeIdentifiers

struct OTPSetupView: View {
    let model: LibraryModel
    let detail: EntryDetail
    @State private var input = ""
    @State private var imageFile: URL?
    @State private var imageError: String?
    @State private var remove = false
    private var uri: String? { TimeCode.setupURI(input, label: detail.row.title) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("设置一次性验证码").font(.title2.bold()).padding()
            Form {
                LabeledContent("条目", value: detail.row.title)
                SecureField(detail.row.hasOTP ? "新的设置密钥或 otpauth 链接" : "设置密钥或 otpauth 链接", text: $input)
                Button("从二维码图片读取…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.image]
                    if panel.runModal() == .OK { imageFile = panel.url }
                }.disabled(imageFile != nil)
                if let imageError { Text(imageError).foregroundStyle(.red) }
                if !input.isEmpty && uri == nil { Text(VaultError.invalidOTP.localizedDescription).foregroundStyle(.red) }
                if let uri {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        if let code = TimeCode.read(uri, at: timeline.date) {
                            LabeledContent("验证码预览", value: code.value).monospacedDigit()
                        }
                    }
                }
                if detail.row.hasOTP { Button("移除验证码…", role: .destructive) { remove = true } }
            }.formStyle(.grouped)
            EditorFooter(model: model, valid: uri != nil && imageFile == nil) {
                if let uri { model.save(.setOTP(entry: detail.row.id, uri: uri)) }
            }
        }
        .frame(width: 440, height: 340).interactiveDismissDisabled()
        .task(id: imageFile) {
            guard let file = imageFile else { return }
            imageError = nil
            do {
                let value = try await Task.detached(priority: .userInitiated) {
                    let scoped = file.startAccessingSecurityScopedResource()
                    defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                    return try OTPImage.setupURI(from: file)
                }.value
                guard !Task.isCancelled else { return }
                input = value
            } catch { if !Task.isCancelled { imageError = error.localizedDescription } }
            imageFile = nil
        }
        .alert("移除此条目的验证码？", isPresented: $remove) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { model.save(.setOTP(entry: detail.row.id, uri: nil)) }
        }
    }
}
