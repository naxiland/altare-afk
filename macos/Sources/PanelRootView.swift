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
                    Text("\(runningCount) 个账号运行中 · 自动挂机")
                        .font(.system(size: 9))
                        .foregroundColor(palette.textMuted)
                }

                Spacer(minLength: 4)

                IconPillButton(systemName: "gearshape", palette: palette) {
                    withAnimation(.easeOut(duration: 0.16)) { showSettings = true }
                }
                IconPillButton(systemName: "power", palette: palette,
                               tint: store.isRunning ? palette.textSecondary : .orange) {
                    store.setRunning(!store.isRunning)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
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
        store.accounts.filter { $0.enabled && store.stateText[$0.id] == "运行中" }.count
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
