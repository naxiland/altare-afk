import SwiftUI
import AppKit

struct SettingsPanel: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var theme: ThemeStore
    let palette: ThemePalette
    let onClose: () -> Void

    @State private var launchAtLogin = false
    @State private var syncing = false
    @State private var toast: String?

    var body: some View {
        VStack(spacing: 8) {
            headerCard

            appearanceCard
            behaviorCard
            dataCard
            footer
        }
        .onAppear { launchAtLogin = (SMAppServiceProxy.status == .enabled) }
    }

    // MARK: - 头部

    private var headerCard: some View {
        SurfaceCard(palette: palette) {
            HStack(spacing: 7) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(palette.accent)
                Text("设置")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer(minLength: 4)
                IconPillButton(systemName: "xmark", palette: palette) { onClose() }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
        }
    }

    // MARK: - 外观

    private var appearanceCard: some View {
        SurfaceCard(palette: palette) {
            VStack(alignment: .leading, spacing: 7) {
                sectionTitle("外观", icon: "circle.lefthalf.filled")
                HStack(spacing: 5) {
                    ForEach(ThemeMode.allCases) { mode in
                        themeChip(mode)
                    }
                }
            }
            .padding(9)
        }
    }

    private func themeChip(_ mode: ThemeMode) -> some View {
        let selected = theme.mode == mode
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { theme.mode = mode }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 9))
                Text(mode.displayName)
                    .font(.system(size: 9.5, weight: .medium))
            }
            .foregroundColor(selected ? palette.onAccentText : palette.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? palette.accent : palette.cardHover)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 启动与运行

    private var behaviorCard: some View {
        SurfaceCard(palette: palette) {
            VStack(alignment: .leading, spacing: 7) {
                sectionTitle("启动与运行", icon: "power")
                toggleRow("开机自动启动",
                          detail: launchAtLogin ? "已注册为登录项" : "登录后自动开始挂机",
                          isOn: Binding(get: { launchAtLogin }, set: { setLoginItem($0) }))
                Rectangle().fill(palette.borderHairline).frame(height: 1)
                toggleRow("全部账号运行中",
                          detail: store.isRunning ? "正在保持心跳" : "已暂停所有账号",
                          isOn: Binding(get: { store.isRunning },
                                        set: { store.setRunning($0) }))
                Rectangle().fill(palette.borderHairline).frame(height: 1)
                toggleRow("自动同步登录凭证",
                          detail: syncDetail,
                          isOn: Binding(get: { store.autoSyncTokens },
                                        set: { store.autoSyncTokens = $0 }))
                HStack {
                    Spacer()
                    Button(syncing ? "同步中…" : "立即同步") {
                        guard !syncing else { return }
                        syncing = true
                        Task {
                            let n = await store.syncTokensOnce()
                            syncing = false
                            toast = n > 0 ? "已更新 \(n) 个凭证" : "凭证已是最新"
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            toast = nil
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(syncing ? palette.textMuted : palette.accent)
                    .disabled(syncing)
                }
                Rectangle().fill(palette.borderHairline).frame(height: 1)
                toggleRow("监控服务器状态",
                          detail: store.monitorServers
                              ? "每 \(store.serverPollSeconds) 秒探测一次端口"
                              : "已关闭，不显示服务器卡片",
                          isOn: Binding(get: { store.monitorServers },
                                        set: { store.monitorServers = $0 }))
                if store.monitorServers {
                    toggleRow("掉线自动重启",
                              detail: store.autoRestartServers
                                  ? "探测到端口无监听时自动发启动指令"
                                  : "只显示状态，不自动操作",
                              isOn: Binding(get: { store.autoRestartServers },
                                            set: { store.autoRestartServers = $0 }))
                    HStack(spacing: 6) {
                        Text("探测间隔")
                            .font(.system(size: 9.5))
                            .foregroundColor(palette.textSecondary)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.serverPollSeconds },
                            set: { store.serverPollSeconds = $0 }
                        )) {
                            Text("30 秒").tag(30)
                            Text("1 分钟").tag(60)
                            Text("5 分钟").tag(300)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.mini)
                        .frame(width: 168)
                    }
                }
            }
            .padding(9)
        }
    }

    // MARK: - 数据

    private var dataCard: some View {
        SurfaceCard(palette: palette) {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("账号与数据", icon: "tray.full")
                infoRow("账号总数", "\(store.accounts.count)")
                infoRow("已启用", "\(store.accounts.filter { $0.enabled }.count)")
                HStack {
                    Text("数据目录")
                        .font(.system(size: 9.5))
                        .foregroundColor(palette.textMuted)
                    Spacer()
                    Button("在访达中打开") {
                        let dir = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Library/Application Support/AltareAFK")
                        NSWorkspace.shared.open(dir)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(palette.accent)
                }
            }
            .padding(9)
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Text("Altare AFK")
                .font(.system(size: 9))
                .foregroundColor(palette.textMuted)
            Spacer(minLength: 4)
            Button("完成") { onClose() }
                .buttonStyle(.plain)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(palette.onAccentText)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.accent)
                )
        }
        .padding(.horizontal, 2)
    }

    private var syncDetail: String {
        if let toast { return toast }
        return store.autoSyncTokens ? "每 30 分钟从浏览器读取最新会话" : "已关闭，仅在凭证失效时尝试"
    }

    // MARK: - 组件

    private func sectionTitle(_ text: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9))
                .foregroundColor(palette.accent)
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(palette.textPrimary)
        }
    }

    private func toggleRow(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(palette.textPrimary)
                Text(detail)
                    .font(.system(size: 9))
                    .foregroundColor(palette.textMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .tint(palette.accent)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundColor(palette.textMuted)
            Spacer()
            Text(value)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(palette.textSecondary)
                .monospacedDigit()
        }
    }

    // MARK: - 开机自启

    private func setLoginItem(_ enabled: Bool) {
        do {
            if enabled { try SMAppServiceProxy.register() } else { try SMAppServiceProxy.unregister() }
            launchAtLogin = enabled
        } catch {
            launchAtLogin = (SMAppServiceProxy.status == .enabled)
            store.log("开机自启设置失败: \(error.localizedDescription)")
        }
    }
}