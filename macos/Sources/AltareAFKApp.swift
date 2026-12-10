import SwiftUI
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关窗后继续后台心跳，从菜单栏或 Dock 重新打开
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async {
            for window in NSApp.windows {
                window.isReleasedWhenClosed = false
            }

        }
    }

    private func hideMainWindow() {
        DispatchQueue.main.async {
            for window in NSApp.windows {
                window.isReleasedWhenClosed = false
                window.orderOut(nil)
            }
        }
    }

    /// 把主窗口叫到前台；若已被关闭则重新创建
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)

        if let window = NSApp.windows.first(where: { $0.contentViewController != nil || $0.isVisible }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }

        // 窗口不存在时通过 Dock 菜单的“新建窗口”恢复
        if let item = NSApp.mainMenu?.items
            .compactMap({ $0.submenu })
            .flatMap({ $0.items })
            .first(where: { $0.action == #selector(NSApplication.newWindowForTab(_:)) }) {
            NSApp.sendAction(item.action!, to: item.target, from: item)
        }
    }
}

@main
struct AltareAFKApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()
    @StateObject private var theme = ThemeStore()

    var body: some Scene {
        WindowGroup {
            Color.clear
                .frame(width: 0, height: 0)
                .onAppear {
                    StatusBarController.shared.install(store: store, theme: theme)
                    DispatchQueue.main.async {
                        for window in NSApp.windows {
                            window.isReleasedWhenClosed = false
                            window.orderOut(nil)
                        }
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1, height: 1)
        .windowResizability(.contentSize)
    }
}