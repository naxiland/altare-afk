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

func openAFKPage() {
    guard let url = URL(string: "https://console.altare.gg/billing/rewards/afk") else { return }
    NSWorkspace.shared.open(url)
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
        // 暂停 / 启动中：用一个明确的中性色，别和“异常”混淆
        if text.contains("暂停") || text.contains("启动中") { return .orange }
        return .yellow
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
