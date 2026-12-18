import SwiftUI
import AppKit

struct PanelRootView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var theme: ThemeStore
    @State private var showPaste = false
    @State private var showAdd = false
    @State private var showSettings = false
    @State private var showLogs = false
    @State private var draggingID: UUID?

    private var palette: ThemePalette { theme.palette }

    var body: some View {
        VStack(spacing: 8) {
            if showSettings {
                SettingsPanel(palette: palette, onClose: {
                    withAnimation(.easeOut(duration: 0.16)) { showSettings = false }
                })
                .environmentObject(store)
                .environmentObject(theme)
                .transition(.opacity)
            } else {
                headerCard
                accountCard
                if store.monitorServers { serverCard }
                statsStrip
            }
        }
        .padding(.top, PanelMetrics.arrowHeight + 8)
        .padding(.horizontal, PanelMetrics.outerInset)
        .padding(.bottom, 10)
        .frame(width: PanelMetrics.contentWidth)
        .fixedSize(horizontal: false, vertical: true)
        .preferredColorScheme(theme.preferredColorScheme)
        .onChange(of: showSettings) { _ in
            requestRelayout()
        }
        .onReceive(NotificationCenter.default.publisher(for: .altareOpenSettings)) { _ in
            withAnimation(.easeOut(duration: 0.16)) { showSettings = true }
        }
        .onChange(of: store.accounts.count) { _ in
            requestRelayout()
        }
        .sheet(isPresented: $showPaste) { PasteImportView().environmentObject(store) }
        .sheet(isPresented: $showAdd) { AddAccountView().environmentObject(store) }
        .sheet(isPresented: $showLogs) { LogsView().environmentObject(store) }
    }

    /// 一次性通知面板重算尺寸（避免响应式循环）
    private func requestRelayout() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NotificationCenter.default.post(name: .altarePanelContentChanged, object: nil)
        }
    }

    // MARK: - 头部卡片

    private var headerCard: some View {
        SurfaceCard(palette: palette) {
            HStack(spacing: 7) {
                Image(nsImage: BadgeRenderer.headerImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 0) {
                    Text("Altare AFK")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text(store.isRunning
                         ? "\(runningCount) 个账号运行中 · 自动挂机"
                         : "已暂停 · 不再发送心跳")
                        .font(.system(size: 9))
                        .foregroundColor(store.isRunning ? palette.textMuted : .orange)
                }

                Spacer(minLength: 4)

                IconPillButton(systemName: "gearshape", palette: palette) {
                    withAnimation(.easeOut(duration: 0.16)) { showSettings = true }
                }
                IconPillButton(systemName: "power", palette: palette,
                               tint: store.isRunning ? palette.textSecondary : .orange) {
                    // 捕获点击瞬间的目标值，重复事件不会来回翻转
                    let target = !store.isRunning
                    store.setRunning(target)
                }
                .help(store.isRunning ? "暂停挂机（不再发送心跳）" : "继续挂机")

                IconPillButton(systemName: "xmark", palette: palette) {
                    NSApplication.shared.terminate(nil)
                }
                .help("退出 Altare AFK")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
        }
    }

    // MARK: - 服务器监控卡片

    private var allServers: [(account: Account, snapshot: ServerSnapshot)] {
        store.accounts.flatMap { acc in
            (store.servers[acc.id] ?? []).map { (acc, $0) }
        }
    }

    private var serverCard: some View {
        SurfaceCard(palette: palette) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text("服务器")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    let up = allServers.filter { $0.snapshot.runtime == .running }.count
                    Text("\(up)/\(allServers.count)")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(up == allServers.count && !allServers.isEmpty
                                         ? .green : palette.textSecondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4).fill(palette.cardHover)
                        )
                    Spacer(minLength: 2)
                    TextButton("刷新", palette: palette) {
                        Task { await store.refreshAllServers() }
                    }
                }

                if allServers.isEmpty {
                    Text(store.accounts.isEmpty ? "还没有账号" : "正在读取服务器…")
                        .font(.system(size: 10))
                        .foregroundColor(palette.textMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                } else {
                    VStack(spacing: 4) {
                        ForEach(allServers, id: \.snapshot.serverId) { item in
                            ServerRowView(account: item.account,
                                          snapshot: item.snapshot,
                                          palette: palette)
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    // MARK: - 账号卡片

    private var accountCard: some View {
        SurfaceCard(palette: palette) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text("账号")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text("\(store.accounts.count)")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(palette.textSecondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(palette.cardHover)
                        )
                    Spacer(minLength: 2)
                    TextButton("扫描", palette: palette) { store.importFromBrowsers() }
                    TextButton("粘贴", palette: palette) { showPaste = true }
                    TextButton("添加", palette: palette) { showAdd = true }
                    TextButton("日志", palette: palette) { showLogs = true }
                }

                if store.accounts.isEmpty {
                    Text("还没有账号")
                        .font(.system(size: 10))
                        .foregroundColor(palette.textMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                } else {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(store.accounts) { acc in
                                AccountRowView(account: acc, palette: palette)
                                    .opacity(draggingID == acc.id ? 0.4 : 1)
                                    .onDrag {
                                        draggingID = acc.id
                                        return NSItemProvider(object: acc.id.uuidString as NSString)
                                    }
                                    .onDrop(of: [.text],
                                            delegate: AccountDropDelegate(
                                                target: acc,
                                                store: store,
                                                dragging: $draggingID))
                            }
                        }
                    }
                    .frame(maxHeight: 210)
                }
            }
            .padding(8)
        }
    }

    // MARK: - 底部指标

    private var statsStrip: some View {
        HStack(spacing: 6) {
            statCard(title: "今日合计", value: "+\(creditsText(totalEarned))",
                     color: palette.accent)
            statCard(title: "运行中", value: "\(runningCount)", color: .green)
            statCard(title: "速率", value: "\(creditsText(totalRate))/分",
                     color: palette.textSecondary)
        }
    }

    private func statCard(title: String, value: String, color: Color) -> some View {
        SurfaceCard(palette: palette, cornerRadius: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 8.5))
                    .foregroundColor(palette.textMuted)
                Text(value)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(color)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
        }
    }

    private var runningCount: Int {
        // 暂停时把「已暂停」也算作活跃账号，避免显示成 0 让人误以为出错了
        store.accounts.filter { acc in
            guard acc.enabled else { return false }
            let s = store.stateText[acc.id]
            return s == "运行中" || s == "已暂停" || s == "启动中" || s == "已有会话"
        }.count
    }
    private var totalEarned: Int {
        store.status.values.compactMap { $0.afk?.earnedTodayCents }.reduce(0, +)
    }
    private var totalRate: Int {
        store.status.values.compactMap { $0.afk?.estimatedPerMinuteCents }.reduce(0, +)
    }
}

// MARK: - 正常模式账号行

struct AccountRowView: View {
    @EnvironmentObject var store: Store
    let account: Account
    let palette: ThemePalette
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button { openAFKPage() } label: {
                AvatarBadge(account: account, size: 28)
                    .environmentObject(store)
            }
            .buttonStyle(.plain)
            .help("打开 AFK 页面")

            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text("\(balance)")
                        .font(.system(size: 9.5))
                        .foregroundColor(palette.textSecondary)
                        .monospacedDigit()
                    Text("bolts")
                        .font(.system(size: 8.5))
                        .foregroundColor(palette.textMuted.opacity(0.75))
                    Text("+\(earned)")
                        .font(.system(size: 9.5))
                        .foregroundColor(.green)
                        .monospacedDigit()
                    Text("/\(cap)")
                        .font(.system(size: 8.5))
                        .foregroundColor(palette.textMuted.opacity(0.6))
                        .monospacedDigit()
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 2)

            discordHint
            claimBadge

            if hovered {
                Button {
                    store.removeAccount(account.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 9.5))
                        .foregroundColor(palette.textMuted)
                }
                .buttonStyle(.plain)
                .help("删除账号")
                .transition(.opacity)
            }

            Toggle("", isOn: Binding(
                get: { account.enabled },
                set: { store.setEnabled(account.id, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(palette.accent)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovered ? palette.cardHover : Color.clear)
        )
        .opacity(account.enabled ? 1 : 0.5)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    private var name: String {
        if let p = store.profiles[account.id],
           let n = p.tag ?? p.username ?? p.email, !n.isEmpty { return n }
        return account.label.isEmpty ? String(account.tenantId.prefix(8)) : account.label
    }
    private var balance: String { creditsText(store.tenants[account.id]?.creditsCents) }
    private var earned: String { creditsText(store.status[account.id]?.afk?.earnedTodayCents) }
    private var cap: String { creditsText(store.status[account.id]?.afk?.dailyCapCents) }
    /// 需要绑定 Discord 时给出直达入口
    @ViewBuilder
    private var discordHint: some View {
        if store.stateText[account.id] == "未绑定 Discord" {
            Button {
                if let url = URL(string: "https://console.altare.gg/profile") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text("去绑定")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(palette.accent)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .help("打开 Altare 个人资料页绑定 Discord")
        }
    }

    /// 签到状态胶囊：可领取时是高亮按钮，已签到是淡色标签
    @ViewBuilder
    private var claimBadge: some View {
        if let daily = store.status[account.id]?.daily {
            if daily.canClaim == true {
                Button {
                    store.claimNow(account.id)
                } label: {
                    Text("领取")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(palette.onAccentText)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(palette.accent)
                        )
                }
                .buttonStyle(.plain)
                .help("领取今日签到奖励")
            } else {
                Text(daily.currentStreak.map { "已签 \($0) 天" } ?? "已签到")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(palette.textMuted)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(palette.cardHover)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(palette.borderHairline, lineWidth: 1)
                    )
                    .help("今日已签到")
            }
        }
    }

    private var stateColor: Color {
        let t = store.stateText[account.id] ?? ""
        if !account.enabled { return .gray }
        if t.contains("已满") { return .secondary }
        if t == "运行中" || t == "已有会话" { return .green }
        if t.contains("失效") || t.contains("失败") { return .red }
        if t.contains("重试") { return .orange }
        return .secondary
    }
}

/// 上报面板实际高度，供设置窗口对齐尺寸
struct PanelHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 账号拖拽排序
struct AccountDropDelegate: DropDelegate {
    let target: Account
    let store: Store
    @Binding var dragging: UUID?

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target.id else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            store.moveAccount(dragging, to: target.id)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }

    func dropExited(info: DropInfo) {}
}

// MARK: - 服务器状态行

struct ServerRowView: View {
    @EnvironmentObject var store: Store
    let account: Account
    let snapshot: ServerSnapshot
    let palette: ThemePalette
    @State private var hovered = false

    private var dotColor: Color {
        switch snapshot.runtime {
        case .running: return .green
        case .stopped: return .orange
        case .unreachable: return .red
        case .checking: return .yellow
        case .unknown: return palette.textMuted.opacity(0.5)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if !snapshot.nodeName.isEmpty { parts.append(snapshot.nodeName) }
        if !snapshot.address.isEmpty { parts.append(snapshot.address) }
        if snapshot.runtime == .stopped, let since = snapshot.stoppedSince {
            let mins = Int(Date().timeIntervalSince(since) / 60)
            parts.append(mins >= 1 ? "停了 \(mins) 分钟" : "刚停")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            // 状态徽标：与账号行的头像同尺寸（28），保证两块卡片的文字左边缘对齐
            ZStack {
                Circle()
                    .fill(dotColor.opacity(0.18))
                    .frame(width: 28, height: 28)
                Circle()
                    .fill(dotColor)
                    .frame(width: 9, height: 9)
                    .overlay(
                        Circle().stroke(dotColor.opacity(0.35), lineWidth: 3)
                            .opacity(snapshot.runtime == .running ? 1 : 0)
                    )
            }
            .frame(width: 34, height: 34)
            .help(snapshot.runtime.label)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(snapshot.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                        .lineLimit(1)
                    Text(snapshot.runtime.label)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundColor(dotColor)
                }
                Text(subtitle)
                    .font(.system(size: 8.5))
                    .foregroundColor(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 2)

            if hovered {
                if snapshot.runtime == .running {
                    Button {
                        store.restartServer(accountId: account.id, serverId: snapshot.serverId)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("重启服务器")
                } else {
                    Button {
                        store.startServer(accountId: account.id, serverId: snapshot.serverId)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(.green)
                    }
                    .buttonStyle(.plain)
                    .help("启动服务器")
                }

                Button {
                    if let url = URL(string: "https://console.altare.gg") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 9.5))
                        .foregroundColor(palette.textMuted)
                }
                .buttonStyle(.plain)
                .help("打开 Altare 控制台")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovered ? palette.cardHover : Color.clear)
        )
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}
