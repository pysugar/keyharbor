import AppKit
import SwiftUI
import KeyHarborKit

@main
struct KeyHarborApp: App {
    @State private var model = LibraryModel()

    var body: some Scene {
        Window("钥港", id: "library") {
            LibraryWindow(model: model)
                .onOpenURL { model.choose($0) }
        }
        .defaultSize(width: 1080, height: 690)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建条目…", systemImage: "plus") { model.newEntry() }
                    .keyboardShortcut("n").disabled(!model.canEdit)
                Button("新建密码库…") { model.createFile() }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.busy || model.sheet != nil)
                Button("打开密码库…") { model.openFile() }
                    .keyboardShortcut("o").disabled(model.busy || model.sheet != nil)
            }
            CommandMenu("密码库") {
                Button("密码生成器…", action: model.showGenerator).keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(model.busy || model.sheet != nil)
                Button("搜索条目") { model.focusSearch() }.keyboardShortcut("f").disabled(model.index == nil || model.sheet != nil)
                Button("密码健康检查…", action: model.showPasswordHealth)
                    .disabled(model.index == nil || model.busy || model.sheet != nil)
                Button("编辑条目…") { model.editEntry() }.keyboardShortcut("e").disabled(!model.editableSelection)
                Button("复制密码") { model.copyPassword() }.keyboardShortcut("c", modifiers: [.shift, .command])
                    .disabled(!model.canCopyPassword)
                Button("复制验证码") { model.copyOTP() }.keyboardShortcut("t", modifiers: [.shift, .command])
                    .disabled(model.detail?.row.hasOTP != true || model.sheet != nil)
                Button("复制用户名") { model.copyUsername() }.keyboardShortcut("b")
                    .disabled(!model.canCopyUsername)
                Button("打开网址") { model.openWebsite() }.keyboardShortcut("u")
                    .disabled(!model.canOpenWebsite)
                Button("大字显示密码") { model.showLargeTypePassword() }.keyboardShortcut("y")
                    .disabled(!model.canCopyPassword)
                Divider()
                Button(model.touchIDEnrolled ? "停用此库的 Touch ID" : "为此库启用 Touch ID…", action: model.manageTouchID)
                    .disabled(model.index == nil || !model.canManageTouchID || model.busy || model.sheet != nil)
                Button("从备份恢复…", action: model.showRecovery).disabled(model.busy || model.sheet != nil)
                Button("在访达中显示最新备份") { model.showBackup() }.disabled(model.index == nil || model.busy || model.sheet != nil)
                Button("锁定密码库") { model.lock() }.keyboardShortcut("l").disabled(model.index == nil && !model.busy)
            }
        }
        Settings { SecurityPreferences() }
    }
}
