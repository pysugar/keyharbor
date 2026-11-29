import AppKit
import SwiftUI

@MainActor
final class SecurityMonitor: NSObject {
    private let lockVault: @MainActor () -> Void
    private let checkIdle: @MainActor () -> Void
    private var events: Any?
    private var timer: Timer?

    init(activity: @escaping @MainActor () -> Void, check: @escaping @MainActor () -> Void, lock: @escaping @MainActor () -> Void) {
        lockVault = lock
        checkIdle = check
        super.init()
        events = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged]) { event in
            activity()
            return event
        }
        let interval = Timer(timeInterval: 1, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
        RunLoop.main.add(interval, forMode: .common)
        timer = interval
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(self, selector: #selector(lockNow(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(lockNow(_:)),
            name: .init("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
        NotificationCenter.default.addObserver(self, selector: #selector(lockNow(_:)), name: NSApplication.willTerminateNotification, object: nil)
    }
    @objc private func lockNow(_ notification: Notification) { lockVault() }
    @objc private func tick(_ timer: Timer) { checkIdle() }
}

struct SecurityPreferences: View {
    static let idleKey = "idleLockMinutes"
    static let clipboardKey = "clipboardSeconds"
    @AppStorage(Self.idleKey) private var idle = 5
    @AppStorage(Self.clipboardKey) private var clipboard = 30

    var body: some View {
        Form {
            Section("安全") {
                Picker("应用闲置后锁定", selection: $idle) {
                    ForEach([1, 5, 15, 30], id: \.self) { Text("\($0) 分钟").tag($0) }
                }
                Picker("复制后清除剪贴板", selection: $clipboard) {
                    ForEach([15, 30, 60], id: \.self) { Text("\($0) 秒").tag($0) }
                }
                Text("Mac 锁屏、睡眠或切换用户时，密码库会立即锁定。").font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).frame(width: 420, height: 205)
    }
}
