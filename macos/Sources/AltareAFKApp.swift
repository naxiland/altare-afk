import SwiftUI
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关窗后继续后台心跳，从菜单栏或 Dock 重新打开
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 窗口关闭时不释放，保证菜单栏“打开主窗口”能恢复
        DispatchQueue.main.async {
            for window in NSApp.windows {
                window.isReleasedWhenClosed = false
            }
        }
    }
}

@main
struct AltareAFKApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 720, height: 540)
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(store)
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

private func menuBarImage() -> NSImage? {
    guard let url = Bundle.main.url(forResource: "MenuIcon", withExtension: "png"),
          let image = NSImage(contentsOf: url) else { return nil }
    image.size = NSSize(width: 18, height: 18)
    return image
}

private func panelLogoImage() -> NSImage? {
    guard let url = Bundle.main.url(forResource: "MenuIcon", withExtension: "png"),
          let image = NSImage(contentsOf: url) else { return nil }
    image.size = NSSize(width: 26, height: 26)
    return image
}

struct MenuBarLabel: View {
    var body: some View {
        Group {
            if let image = menuBarImage() {
                Image(nsImage: image)
            } else {
                Image(systemName: "bolt.fill")
            }
        }
    }
}

struct MenuBarContentView: View {
    @EnvironmentObject var store: Store
    @AppStorage("compactMode") private var compactMode = false
    @State private var loginEnabled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let image = panelLogoImage() {
                    Image(nsImage: image)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Altare AFK")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("\(store.accounts.filter { $0.enabled }.count) 个账号运行中 · 自动挂机")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
                Toggle("自启", isOn: Binding(
                    get: { loginEnabled },
                    set: { setLoginItem($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption2)
                .help("开机自动启动 Altare AFK")
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(.borderless)
                .help("退出")
            }

            HStack {
                Text("账号 · \(store.accounts.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(.green).frame(width: 5, height: 5)
                    Text("30s 心跳")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.45))
                }
            }

            if store.accounts.isEmpty {
                Text("还没有账号，点主窗口添加")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, minHeight: 70)
                    .background(cardBackground, in: RoundedRectangle(cornerRadius: 10))
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8),
                                        GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(store.accounts) { acc in
                            VStack(spacing: 5) {
                                AvatarBadge(account: acc, size: 36)
                                    .environmentObject(store)
                                Text(profileName(acc))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                HStack(spacing: 3) {
                                    Text(creditsText(store.tenants[acc.id]?.creditsCents))
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                    Text("bolts")
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.45))
                                }
                                Text("+\(creditsText(store.status[acc.id]?.afk?.earnedTodayCents)) 今日")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 4)
                            .background(cardBackground, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.white.opacity(0.07), lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { showMainWindow() }
                        }
                    }
                }
                .frame(height: menuGridHeight)
            }

            HStack(spacing: 8) {
                miniTile(title: "今日合计", value: "+\(creditsText(totalToday))")
                miniTile(title: "运行中", value: "\(activeCount)")
                miniTile(title: "速率", value: "\(creditsText(totalRate))/分")
            }

            Divider().background(Color.white.opacity(0.08))

            HStack(spacing: 6) {
                panelButton(icon: "macwindow", title: "主窗口") { showMainWindow() }
                panelButton(icon: compactMode ? "square.resize.up" : "square.resize.down",
                            title: compactMode ? "完整" : "极简") {
                    compactMode.toggle()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { showMainWindow() }
                }
                panelButton(icon: store.isRunning ? "pause.fill" : "play.fill",
                            title: store.isRunning ? "暂停" : "继续") {
                    store.setRunning(!store.isRunning)
                }
                panelButton(icon: "arrow.triangle.2.circlepath", title: "扫描") {
                    store.importFromBrowsers()
                }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.13, blue: 0.22),
                         Color(red: 0.05, green: 0.07, blue: 0.12)],
                startPoint: .top, endPoint: .bottom
            ),
            in: RoundedRectangle(cornerRadius: 16)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .preferredColorScheme(.dark)
        .onAppear { loginEnabled = (SMAppService.mainApp.status == .enabled) }
    }

    private func setLoginItem(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginEnabled = enabled
            store.log(enabled ? "已开启开机自启" : "已关闭开机自启")
        } catch {
            loginEnabled = (SMAppService.mainApp.status == .enabled)
            store.log("开机自启设置失败: \(error.localizedDescription)")
        }
    }

    private var menuGridHeight: CGFloat {
        let rows = max(1, Int(ceil(Double(store.accounts.count) / 2.0)))
        return min(300, CGFloat(rows * 112))
    }

    private var cardBackground: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.09), Color.white.opacity(0.03)],
            startPoint: .top, endPoint: .bottom
        )
    }

    private var totalToday: Int {
        store.status.values.compactMap { $0.afk?.earnedTodayCents }.reduce(0, +)
    }

    private var totalRate: Int {
        store.status.values.compactMap { $0.afk?.estimatedPerMinuteCents }.reduce(0, +)
    }

    private var activeCount: Int {
        store.accounts.filter { $0.enabled && store.stateText[$0.id] == "运行中" }.count
    }

    private func miniTile(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private func panelButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                Text(title)
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
    }

    private func profileName(_ acc: Account) -> String {
        if let p = store.profiles[acc.id] {
            let name = p.tag ?? p.username ?? p.email ?? ""
            if !name.isEmpty { return name }
        }
        return acc.label.isEmpty ? String(acc.tenantId.prefix(8)) : acc.label
    }

    private func dotColor(_ acc: Account) -> Color {
        let text = store.stateText[acc.id] ?? ""
        if !acc.enabled { return .gray }
        if text.contains("已满") { return .secondary }
        if text == "运行中" || text == "已有会话" { return .green }
        if text.contains("失效") || text.contains("失败") { return .red }
        if text.contains("重试") { return .orange }
        return .yellow
    }

    private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where !window.isMiniaturized {
            window.makeKeyAndOrderFront(nil)
        }
    }
}
