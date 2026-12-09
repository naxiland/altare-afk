import SwiftUI
import AppKit

private let afkConsoleCommand = "copy(JSON.stringify({manhattan_token:localStorage.getItem('manhattan_token'),altare_selected_tenant_id:localStorage.getItem('altare_selected_tenant_id')}))"

private struct PastedCredentials {
    let token: String
    let tenant: String
}

private func parseCredentials(_ raw: String) -> PastedCredentials? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }

    func valueAfter(_ key: String) -> String {
        let lower = text.lowercased()
        for line in lower.components(separatedBy: .newlines) {
            for separator in ["=", ":"] {
                let parts = line.components(separatedBy: separator)
                if parts.count >= 2, parts[0].contains(key) {
                    return parts.dropFirst().joined(separator: separator)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                }
            }
        }
        return ""
    }

    var token = ""
    var tenant = ""

    if let data = text.data(using: .utf8),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        token = (obj["manhattan_token"] as? String)
            ?? (obj["altare_session"] as? String)
            ?? (obj["token"] as? String)
            ?? ""
        tenant = (obj["altare_selected_tenant_id"] as? String)
            ?? (obj["tenantId"] as? String)
            ?? (obj["tenant_id"] as? String)
            ?? ""
    }

    if token.isEmpty {
        token = valueAfter("manhattan_token")
        if token.isEmpty { token = valueAfter("altare_session") }
        if token.isEmpty { token = valueAfter("token") }
    }
    if tenant.isEmpty {
        tenant = valueAfter("altare_selected_tenant_id")
        if tenant.isEmpty { tenant = valueAfter("tenant") }
    }

    let ns = text as NSString
    let tokenPattern = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\\.[0-9a-fA-F]{32,64}"
    if token.isEmpty,
       let regex = try? NSRegularExpression(pattern: tokenPattern),
       let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
        token = ns.substring(with: match.range)
    }

    if tenant.isEmpty {
        let uuidPattern = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
        if let regex = try? NSRegularExpression(pattern: uuidPattern) {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let candidate = ns.substring(with: match.range)
                if token.isEmpty || !token.hasPrefix(candidate) {
                    tenant = candidate
                    break
                }
            }
        }
    }

    guard !token.isEmpty else { return nil }
    return PastedCredentials(token: token, tenant: tenant)
}

private func openAFKPage() {
    guard let url = URL(string: "https://console.altare.gg/billing/rewards/afk") else { return }
    NSWorkspace.shared.open(url)
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @AppStorage("compactMode") private var compactMode = false
    @State private var showAdd = false
    @State private var showLogs = false
    @State private var showPaste = false
    @State private var selectedCompact: UUID? = nil

    var body: some View {
        Group {
            if compactMode { compactView } else { fullView }
        }
        .sheet(isPresented: $showAdd) { AddAccountView().environmentObject(store) }
        .sheet(isPresented: $showPaste) { PasteImportView().environmentObject(store) }
        .sheet(isPresented: $showLogs) { LogsView().environmentObject(store) }
        .onAppear { resizeForCompact() }
    }

    // MARK: - 完整视图

    private var fullView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Altare AFK").font(.title2).bold()
                    Text("\(store.accounts.filter { $0.enabled }.count) 个账号启用 · 每 30 秒心跳 · 无需浏览器")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("极简") { setCompact(true) }
                Button(store.isRunning ? "暂停全部" : "继续全部") { store.setRunning(!store.isRunning) }
            }

            HStack(spacing: 8) {
                Button("扫描浏览器") { store.importFromBrowsers() }
                Button("粘贴导入") { showPaste = true }
                Button("手动添加") { showAdd = true }
                Spacer()
                Button("日志") { showLogs = true }
            }

            if let error = store.errorMessage {
                HStack {
                    Text(error).font(.caption).foregroundStyle(.red)
                    Spacer()
                    Button("权限设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }.font(.caption)
                    Button("关闭") { store.errorMessage = nil }.font(.caption)
                }
            }

            Divider()

            if store.accounts.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("还没有账号").font(.headline)
                    Text("点“扫描浏览器”自动抓取，或粘贴一段包含 Token 的文本")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("扫描浏览器") { store.importFromBrowsers() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(store.accounts) { account in
                        AccountRow(account: account)
                    }
                }
                .listStyle(.inset)
            }

            HStack {
                Text("数据: ~/Library/Application Support/AltareAFK")
                    .font(.caption2).foregroundStyle(.tertiary)
                Spacer()
            }
        }
        .padding(14)
        .frame(minWidth: 660, minHeight: 460)
    }

    // MARK: - 极简视图（只显示红绿灯 + 积分）

    private var compactView: some View {
        VStack(spacing: 6) {
            if store.accounts.isEmpty {
                Text("还没有账号")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.fixed(52), spacing: 6), count: 4),
                        spacing: 8
                    ) {
                        ForEach(store.accounts) { acc in
                            AvatarBadge(account: acc)
                                .onTapGesture { selectedCompact = acc.id }
                                .help(compactTooltip(acc))
                                .popover(isPresented: Binding(
                                    get: { selectedCompact == acc.id },
                                    set: { if !$0 { selectedCompact = nil } }
                                )) {
                                    CompactDetail(account: acc).environmentObject(store)
                                }
                        }
                    }
                    .padding(4)
                }
                .frame(maxHeight: compactGridHeight)
            }
            HStack {
                Text("\(store.accounts.count) 个")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button { setCompact(false) } label: {
                    Label("展开", systemImage: "rectangle.expand.vertical")
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
        .padding(8)
        .frame(width: 240, height: compactWindowHeight)
        .onExitCommand { setCompact(false) }
    }

    private var compactGridHeight: CGFloat {
        let rows = max(1, Int(ceil(Double(store.accounts.count) / 4.0)))
        return min(320, CGFloat(rows * 60))
    }

    private var compactWindowHeight: CGFloat {
        store.accounts.isEmpty ? 100 : min(400, compactGridHeight + 46)
    }

    private func compactTooltip(_ acc: Account) -> String {
        let name: String = {
            if let p = store.profiles[acc.id],
               let n = p.tag ?? p.username ?? p.email, !n.isEmpty { return n }
            return acc.label.isEmpty ? String(acc.tenantId.prefix(8)) : acc.label
        }()
        let s = store.status[acc.id]
        return "\(name) · \(store.stateText[acc.id] ?? "待启动") · 今日 AFK \(creditsText(s?.afk?.earnedTodayCents)) / 上限 \(creditsText(s?.afk?.dailyCapCents))"
    }

    private func dotColor(_ acc: Account) -> Color {
        let text = store.stateText[acc.id] ?? ""
        if !acc.enabled { return .gray }
        if text == "运行中" || text == "已有会话" { return .green }
        if text.contains("失效") || text.contains("失败") { return .red }
        if text.contains("重试") { return .orange }
        return .yellow
    }

    private func setCompact(_ value: Bool) {
        compactMode = value
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { resizeForCompact() }
    }

    private func resizeForCompact() {
        guard let window = NSApp.windows.first(where: { $0.isVisible }) else { return }
        let size = compactMode
            ? NSSize(width: 248, height: store.accounts.isEmpty ? 108 : min(408, compactGridHeight + 54))
            : NSSize(width: 720, height: 540)
        window.setContentSize(size)
    }
}

struct AvatarBadge: View {
    @EnvironmentObject var store: Store
    let account: Account
    var size: CGFloat = 52

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let uri = store.profiles[account.id]?.avatarUrl,
                   let image = avatarImage(from: uri) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Circle().fill(Color.secondary.opacity(0.25))
                    Text(initial).font(.system(size: size / 3)).bold().foregroundStyle(.primary)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())

            Circle()
                .fill(statusColor)
                .frame(width: max(10, size * 0.26), height: max(10, size * 0.26))
                .overlay(Circle().stroke(Color.white, lineWidth: 2))
        }
        .frame(width: size + 6, height: size + 6)
    }

    private var initial: String {
        let name = store.profiles[account.id]?.tag ?? account.label
        return name.isEmpty ? "?" : String(name.prefix(1).uppercased())
    }

    private var statusColor: Color {
        let text = store.stateText[account.id] ?? ""
        if !account.enabled { return .gray }
        if text.contains("已满") { return .secondary }
        if text == "运行中" || text == "已有会话" { return .green }
        if text.contains("失效") || text.contains("失败") { return .red }
        if text.contains("重试") { return .orange }
        return .yellow
    }
}

struct CompactDetail: View {
    @EnvironmentObject var store: Store
    let account: Account

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                AvatarBadge(account: account).environmentObject(store)
                VStack(alignment: .leading) {
                    Text(name).font(.headline)
                    if let email = store.profiles[account.id]?.email {
                        Text(email).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Text("状态: \(store.stateText[account.id] ?? "待启动")").font(.caption)
            if let t = store.tenants[account.id] {
                Text("余额 \(creditsText(t.creditsCents)) bolts")
            }
            if let s = store.status[account.id] {
                Text("今日 AFK \(creditsText(s.afk?.earnedTodayCents)) / 上限 \(creditsText(s.afk?.dailyCapCents))")
                Text("速率 ≈\(creditsText(s.afk?.estimatedPerMinuteCents))/分 · 在线 \(s.afk?.activeCount ?? 0)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let did = store.profiles[account.id]?.discordId {
                Text("Discord ID: \(did)").font(.caption2).foregroundStyle(.tertiary)
            }
            Button("打开 AFK 页面") { openAFKPage() }
                .font(.caption)
        }
        .padding(12)
        .frame(width: 260)
    }

    private var name: String {
        if let p = store.profiles[account.id],
           let n = p.tag ?? p.username ?? p.email, !n.isEmpty { return n }
        return account.label.isEmpty ? String(account.tenantId.prefix(8)) : account.label
    }
}

struct AccountRow: View {
    @EnvironmentObject var store: Store
    let account: Account

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button { openAFKPage() } label: {
                AvatarBadge(account: account, size: 44)
                    .environmentObject(store)
            }
            .buttonStyle(.plain)
            .help("打开 AFK 奖励页面")

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(displayName)
                        .font(.system(size: 14, weight: .semibold))
                    Text(String(account.tenantId.prefix(8)))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                    if !account.label.isEmpty && account.label != displayName {
                        Text(account.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                }

                Text(store.profiles[account.id]?.email ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    MetricBlock(title: "总余额", value: balanceText, unit: "bolts")
                    MetricBlock(title: "今日 AFK", value: afkText, unit: "/ \(capText) 上限")
                    MetricBlock(title: "速率", value: rateText, unit: "/分")
                }

                HStack(spacing: 10) {
                    Text(stateText)
                        .font(.caption2)
                        .foregroundStyle(stateColor)
                    if let did = store.profiles[account.id]?.discordId, !did.isEmpty {
                        Text("Discord \(did)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if let last = store.lastBeat[account.id] {
                        Text("心跳 \(last.formatted(.dateTime.hour().minute().second()))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 10) {
                Toggle("", isOn: Binding(
                    get: { account.enabled },
                    set: { store.setEnabled(account.id, $0) }
                )).labelsHidden()
                HStack(spacing: 6) {
                    Button("刷新") { store.refreshNow(account.id) }
                    if store.status[account.id]?.daily?.canClaim == true {
                        Button("领取") { store.claimNow(account.id) }
                    }
                    Toggle("自动", isOn: Binding(
                        get: { account.autoClaimDaily },
                        set: { store.setAutoClaim(account.id, $0) }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption2)
                    Button(role: .destructive) { store.removeAccount(account.id) } label: {
                        Image(systemName: "trash")
                    }.buttonStyle(.borderless)
                }
                .font(.caption2)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(NSColor.controlBackgroundColor))
        )
    }

    private var balanceText: String {
        creditsText(store.tenants[account.id]?.creditsCents)
    }

    private var afkText: String {
        creditsText(store.status[account.id]?.afk?.earnedTodayCents)
    }

    private var capText: String {
        creditsText(store.status[account.id]?.afk?.dailyCapCents)
    }

    private var rateText: String {
        creditsText(store.status[account.id]?.afk?.estimatedPerMinuteCents)
    }

    private var displayName: String {
        if let p = store.profiles[account.id] {
            let name = p.tag ?? p.username ?? p.email ?? ""
            if !name.isEmpty { return name }
        }
        return account.label.isEmpty ? "账号" : account.label
    }

    private var stateText: String {
        store.stateText[account.id] ?? (account.enabled ? "待启动" : "已停用")
    }

    private var stateColor: Color {
        let text = stateText
        if !account.enabled { return .gray }
        if text.contains("已满") { return .secondary }
        if text == "运行中" || text == "已有会话" { return .green }
        if text.contains("失效") || text.contains("失败") { return .red }
        if text.contains("重试") { return .orange }
        return .secondary
    }
}

struct MetricBlock: View {
    let title: String
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                Text(unit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct AddAccountView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var token = ""
    @State private var tenantId = ""
    @State private var message = ""
    @State private var messageColor: Color = .secondary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("手动添加账号").font(.title3).bold()

            VStack(alignment: .leading, spacing: 3) {
                Text("不知道下面的 Token 是什么？按这三步做：")
                    .font(.caption).foregroundStyle(.secondary)
                Text("1. 在已登录的 console.altare.gg 页面按 F12 → 点 Console（控制台）")
                Text("2. 点下面的“复制控制台命令”，粘到控制台回车")
                Text("   若提示 Don't paste code：先输入 allow pasting 回车，再粘贴")
                Text("3. 看到 undefined 是正常的，凭证已复制；回这里点“从剪贴板填入”")
            }
            .font(.caption)

            HStack(spacing: 8) {
                Button("复制控制台命令") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(afkConsoleCommand, forType: .string)
                    message = "命令已复制，去浏览器 Console 粘贴回车。"
                    messageColor = .green
                }
                Button("从剪贴板填入") {
                    let raw = NSPasteboard.general.string(forType: .string) ?? ""
                    if let found = parseCredentials(raw) {
                        token = found.token
                        if !found.tenant.isEmpty { tenantId = found.tenant }
                        message = "已填入 Token\(found.tenant.isEmpty ? "" : " 和 Tenant ID")，确认后点“添加”。"
                        messageColor = .green
                    } else {
                        message = "剪贴板里没找到凭证。请确认执行的是复制命令，并把控制台输出的 JSON 复制了。"
                        messageColor = .red
                    }
                }
            }
            .font(.caption)

            if !message.isEmpty {
                Text(message).font(.caption2).foregroundStyle(messageColor)
            }

            Form {
                TextField("备注名（随便写，不写也行）", text: $label)
                TextField("Token（点“从剪贴板填入”会自动填）", text: $token)
                    .textFieldStyle(.roundedBorder)
                TextField("Tenant ID（可留空，会自动反查）", text: $tenantId)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("如果不能用控制台：开发者工具 → Application → Local Storage → https://console.altare.gg，双击 manhattan_token 和 altare_selected_tenant_id 的 Value 复制，再粘贴到上面两个框。")
                Text("Tenant ID 留空时，App 会用 Token 调用 /api/tenants 自动获取。")
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("添加") {
                    guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        message = "Token 还是空的，请先“从剪贴板填入”或直接粘贴。"
                        messageColor = .red
                        return
                    }
                    let cleanTenant = tenantId.trimmingCharacters(in: .whitespacesAndNewlines)
                    if cleanTenant.isEmpty {
                        store.importFromText(token)
                        dismiss()
                    } else {
                        store.addAccount(label: label, token: token, tenantId: cleanTenant)
                        if store.errorMessage == nil { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
    }
}

struct PasteImportView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private let consoleCommand = "copy(JSON.stringify({manhattan_token:localStorage.getItem('manhattan_token'),altare_selected_tenant_id:localStorage.getItem('altare_selected_tenant_id')}))"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("粘贴导入").font(.title3).bold()
            VStack(alignment: .leading, spacing: 4) {
                Text("三步：")
                    .font(.caption).foregroundStyle(.secondary)
                Text("1. 在 console.altare.gg 页面按 F12 → 点 Console（控制台）标签")
                Text("2. 点下面的按钮复制命令，粘到控制台回车")
                Text("   若提示 Don't paste code：先输入 allow pasting 回车，再粘贴")
                Text("3. 出现 undefined 是正常的，凭证已自动复制；回这里 Cmd+V 后点“一键导入”")
            }
            .font(.caption)

            Button("复制控制台命令") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(consoleCommand, forType: .string)
            }
            .font(.caption)

            TextEditor(text: $text)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 200)
                .border(Color.secondary.opacity(0.3))
            Text("也可以直接贴控制台输出、localStorage 导出、JSON、Cookie 串等任意文本。")
                .font(.caption2).foregroundStyle(.tertiary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("一键导入") {
                    store.importFromText(text)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 620, height: 440)
    }
}

struct LogsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("运行日志").font(.title3).bold()
                Spacer()
                Button("关闭") { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.logs, id: \.self) { line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 700, height: 480)
    }
}
