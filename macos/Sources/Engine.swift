import Foundation
import SwiftUI

@MainActor
final class Store: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var status: [UUID: RewardStatus] = [:]
    @Published var profiles: [UUID: UserProfile] = [:]
    @Published var tenants: [UUID: TenantInfo] = [:]
    @Published var stateText: [UUID: String] = [:]
    @Published var lastBeat: [UUID: Date] = [:]
    @Published var logs: [String] = []
    @Published var isRunning: Bool = true
    @Published var errorMessage: String?

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:145.0) Gecko/20100101 Firefox/145.0"

    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AltareAFK", isDirectory: true)
    }
    private var accountsFile: URL {
        directory.appendingPathComponent("accounts.json")
    }
    private var logFile: URL {
        directory.appendingPathComponent("app.log")
    }

    init() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        loadAccounts()
        // 只有首次运行（配置文件不存在）才迁移旧 launchd 配置；
        // 用户主动删空账号后不应再自动加回来
        if accounts.isEmpty && !FileManager.default.fileExists(atPath: accountsFile.path) {
            migrateLegacyConfig()
        }
        log("已加载 \(accounts.count) 个账号")
        // 启动自检：确认打包的提取脚本在 App 环境下能正常运行
        let probe = runExtractor(["--browsers"])
        log("浏览器扫描自检: 发现 \(probe.count) 个账号")
        if probe.isEmpty {
            log("提示: 若浏览器已登录却扫不到，请重新勾选完全磁盘访问权限（App 更新后授权会失效）")
        }
        errorMessage = nil
        startAll()
    }

    // MARK: - 持久化

    private func loadAccounts() {
        guard let data = try? Data(contentsOf: accountsFile),
              let decoded = try? JSONDecoder().decode([Account].self, from: data) else { return }
        accounts = decoded
    }

    private func saveAccounts() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(accounts) else { return }
        try? data.write(to: accountsFile, options: .atomic)
    }

    /// 把旧 launchd 服务的单账号配置迁移进来
    private func migrateLegacyConfig() {
        let legacy = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/altare-afk/config.json")
        guard let data = try? Data(contentsOf: legacy),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = obj["token"] as? String,
              let tenant = obj["tenant_id"] as? String else { return }
        accounts.append(Account(label: "账号 1", token: token, tenantId: tenant))
        saveAccounts()
        log("已从旧服务迁移 1 个账号")
    }

    // MARK: - 日志

    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(formatter.string(from: Date()))  \(message)"
        logs.insert(line, at: 0)
        if logs.count > 300 { logs = Array(logs.prefix(300)) }

        // 同步落盘，关窗后也能从文件确认心跳状态
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: logFile.path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: logFile)
        }
    }

    // MARK: - 账号管理

    func addAccount(label: String, token: String, tenantId: String) {
        let acc = Account(
            label: label.trimmingCharacters(in: .whitespacesAndNewlines),
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            tenantId: tenantId.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !acc.token.isEmpty, !acc.tenantId.isEmpty else {
            errorMessage = "Token 和 Tenant ID 不能为空"
            return
        }
        if accounts.contains(where: { $0.token == acc.token && $0.tenantId == acc.tenantId }) {
            errorMessage = "该账号已存在"
            return
        }
        accounts.append(acc)
        saveAccounts()
        log("添加账号: \(acc.label.isEmpty ? acc.tenantId : acc.label)")
        if isRunning && acc.enabled { startLoop(for: acc) }
    }

    func removeAccount(_ id: UUID) {
        tasks[id]?.cancel()
        tasks.removeValue(forKey: id)
        accounts.removeAll { $0.id == id }
        status.removeValue(forKey: id)
        stateText.removeValue(forKey: id)
        lastBeat.removeValue(forKey: id)
        saveAccounts()
        log("删除账号")
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[idx].enabled = enabled
        saveAccounts()
        if enabled && isRunning {
            startLoop(for: accounts[idx])
        } else {
            tasks[id]?.cancel()
            tasks.removeValue(forKey: id)
            stateText[id] = "已停用"
        }
    }

    func setAutoClaim(_ id: UUID, _ on: Bool) {
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[idx].autoClaimDaily = on
        saveAccounts()
    }

    func setRunning(_ running: Bool) {
        isRunning = running
        if running { startAll() } else { stopAll() }
        log(running ? "继续全部账号" : "暂停全部账号")
    }

    func refreshNow(_ id: UUID) {
        guard let acc = accounts.first(where: { $0.id == id }) else { return }
        Task {
            await refreshStatus(acc)
            await fetchProfile(acc)
            await fetchTenant(acc)
        }
    }

    func claimNow(_ id: UUID) {
        guard let acc = accounts.first(where: { $0.id == id }) else { return }
        Task {
            let (code, _) = await request(acc, "POST", "/claim")
            log("[\(acc.label)] 手动领取每日奖励: HTTP \(code)")
            await refreshStatus(acc)
        }
    }

    // MARK: - 循环控制

    func startAll() {
        guard isRunning else { return }
        for acc in accounts where acc.enabled { startLoop(for: acc) }
    }

    func stopAll() {
        for (_, task) in tasks { task.cancel() }
        tasks.removeAll()
    }

    private func startLoop(for account: Account) {
        tasks[account.id]?.cancel()
        tasks[account.id] = Task { [weak self] in
            guard let self else { return }
            // 账号多时错峰启动，避免同一秒发出上百个请求
            if self.accounts.count > 8,
               let index = self.accounts.firstIndex(where: { $0.id == account.id }) {
                let offset = UInt64(index % 30)
                try? await Task.sleep(nanoseconds: offset * 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            await self.fetchProfile(account)
            await self.fetchTenant(account)
            await self.refreshStatus(account)   // 启动后立即显示当前积分
            var beats = 0
            var ticks = 0
            var capReached = false
            var backoff: UInt64 = 5
            while !Task.isCancelled {
                guard let current = self.accounts.first(where: { $0.id == account.id }),
                      current.enabled, self.isRunning else {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    continue
                }
                ticks += 1

                // 今日 AFK 已达上限：停止心跳，隔天自动恢复
                if let afk = self.status[current.id]?.afk,
                   let cap = afk.dailyCapCents, cap > 0,
                   let earned = afk.earnedTodayCents, earned >= cap {
                    if !capReached {
                        capReached = true
                        _ = await self.request(current, "POST", "/afk/stop")
                        self.stateText[current.id] = "今日已满"
                        self.log("[\(current.label)] 今日 AFK 已达上限，停止挂机")
                    }
                    if ticks % 20 == 0 {   // 约每 10 分钟检查是否跨天
                        await self.refreshStatus(current)
                        await self.fetchTenant(current)
                    }
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    continue
                }
                if capReached {
                    capReached = false
                    await self.refreshStatus(current)
                    if let afk = self.status[current.id]?.afk,
                       let cap = afk.dailyCapCents, cap > 0,
                       let earned = afk.earnedTodayCents, earned >= cap {
                        capReached = true
                        self.stateText[current.id] = "今日已满"
                        try? await Task.sleep(nanoseconds: 30_000_000_000)
                        continue
                    }
                    let (resumeCode, _) = await self.request(
                        current, "POST", "/afk/start", body: Data("{}".utf8))
                    self.log("[\(current.label)] 新的一天，恢复挂机 HTTP \(resumeCode)")
                    self.stateText[current.id] = resumeCode == 200 || resumeCode == 409 ? "运行中" : "启动失败"
                }

                let (code, _) = await self.request(current, "POST", "/afk/heartbeat")
                var delay: UInt64 = 30

                if code == 200 {
                    beats += 1
                    backoff = 5
                    self.stateText[current.id] = "运行中"
                    self.lastBeat[current.id] = Date()
                    if beats % 5 == 0 { self.log("[\(current.label)] 心跳正常") }
                } else if code == 400 || code == 404 {
                    // 会话过期，重新 start（站点 cap.enabled=false，无需验证码）
                    let (startCode, _) = await self.request(
                        current, "POST", "/afk/start", body: Data("{}".utf8))
                    if startCode == 200 || startCode == 409 {
                        beats += 1
                        backoff = 5
                        self.stateText[current.id] = "运行中"
                        self.lastBeat[current.id] = Date()
                        if startCode == 200 { self.log("[\(current.label)] 会话已重新创建") }
                    } else {
                        delay = backoff
                        backoff = min(backoff * 2, 300)
                        self.stateText[current.id] = "启动失败 (\(startCode))"
                    }
                } else if code == 409 {
                    beats += 1
                    self.stateText[current.id] = "已有会话"
                    self.lastBeat[current.id] = Date()
                } else if code == 401 || code == 403 {
                    self.stateText[current.id] = "凭证失效"
                    delay = backoff
                    backoff = min(backoff * 2, 300)
                    self.log("[\(current.label)] 凭证失效 HTTP \(code)")
                } else {
                    delay = backoff
                    backoff = min(backoff * 2, 300)
                    self.stateText[current.id] = "重试中 (\(code))"
                }

                if beats > 0 && beats % 10 == 0 {
                    await self.refreshStatus(current)
                    await self.fetchTenant(current)   // 余额也跟着刷新
                }
                if current.autoClaimDaily && beats > 0 && beats % 20 == 0 {
                    let st = self.status[current.id]
                    if st?.daily?.canClaim == true {
                        let (c, _) = await self.request(current, "POST", "/claim")
                        self.log("[\(current.label)] 自动领取每日奖励: HTTP \(c)")
                        await self.refreshStatus(current)
                    }
                }

                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            }
        }
    }

    // MARK: - 网络

    private func request(_ acc: Account, _ method: String, _ path: String, body: Data? = nil) async -> (Int, Data?) {
        let base = acc.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/tenants/\(acc.tenantId)/rewards\(path)") else {
            return (0, nil)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.setValue("Bearer \(acc.token)", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            return (0, nil)
        }
    }

    private func requestRaw(_ acc: Account, _ path: String) async -> (Int, Data?) {
        let base = acc.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + path) else { return (0, nil) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("Bearer \(acc.token)", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            return (0, nil)
        }
    }

    private func fetchProfile(_ acc: Account) async {
        let (code, data) = await requestRaw(acc, "/api/user/me")
        guard code == 200, let data,
              let me = try? JSONDecoder().decode(MeResponse.self, from: data),
              let user = me.user else {
            log("[\(acc.label)] 资料获取失败 HTTP \(code)")
            return
        }
        profiles[acc.id] = user
        log("[\(accountLabel(acc))] 资料: \(user.tag ?? user.username ?? user.email ?? user.id ?? "")")
    }

    private func fetchTenant(_ acc: Account) async {
        let (code, data) = await requestRaw(acc, "/api/tenants")
        guard code == 200, let data,
              let list = try? JSONDecoder().decode(TenantsResponse.self, from: data),
              let info = list.items?.first(where: { $0.id == acc.tenantId }) else { return }
        tenants[acc.id] = info
        log("[\(acc.label)] 余额 \(creditsText(info.creditsCents)) bolts")
    }

    private func accountLabel(_ acc: Account) -> String {
        if !acc.label.isEmpty { return acc.label }
        return profiles[acc.id]?.tag ?? String(acc.tenantId.prefix(8))
    }

    private func refreshStatus(_ acc: Account) async {
        let (code, data) = await request(acc, "GET", "")
        guard code == 200, let data,
              let decoded = try? JSONDecoder().decode(RewardStatus.self, from: data) else { return }
        status[acc.id] = decoded
        log("[\(acc.label)] 今日 \(creditsText(decoded.afk?.earnedTodayCents))/\(creditsText(decoded.afk?.dailyCapCents)) 积分")
    }

    // MARK: - 一键导入（浏览器扫描 / 粘贴文本）

    private func runExtractor(_ args: [String]) -> [FFAccount] {
        guard let script = Bundle.main.url(forResource: "extract_accounts", withExtension: "py") else {
            errorMessage = "找不到提取脚本"
            return []
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path] + args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            errorMessage = "无法运行提取脚本: \(error.localizedDescription)"
            return []
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let raw = String(data: output, encoding: .utf8) ?? ""
        guard let found = try? JSONDecoder().decode([FFAccount].self, from: output) else {
            log("提取器原始输出: \(String(raw.prefix(1500)))")
            errorMessage = "未发现账号。可能是系统权限限制：请在“系统设置 → 隐私与安全性 → 完全磁盘访问”中添加 Altare AFK；也可以直接用“粘贴导入”。"
            return []
        }
        return found
    }

    /// 使用时检查是否能读取浏览器配置目录
    private func hasBrowserAccess() -> Bool {
        let fm = FileManager.default
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [
            home + "/Library/Application Support/Firefox/Profiles",
            home + "/Library/Application Support/Google/Chrome",
            home + "/Library/Application Support/Microsoft Edge",
        ]
        return paths.contains { p in
            (try? fm.contentsOfDirectory(atPath: p)) != nil
        }
    }

    func importFromBrowsers() {
        guard hasBrowserAccess() else {
            errorMessage = "无法读取浏览器配置。请在“系统设置 → 隐私与安全性 → 完全磁盘访问”中添加或重新勾选 Altare AFK（App 更新后需要重新勾选），然后重启 App。也可以直接用“粘贴导入”。"
            log("浏览器扫描：权限检查未通过")
            return
        }
        let found = runExtractor(["--browsers"])
        guard !found.isEmpty else {
            errorMessage = "浏览器里没有发现已登录的 Altare 账号。请确认浏览器已登录 console.altare.gg；如刚更新过 App，请重新勾选完全磁盘访问权限。也可以使用“粘贴导入”。"
            log("浏览器扫描：未发现账号")
            return
        }
        Task { await importFound(found, source: "浏览器扫描") }
    }

    func importFromText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { errorMessage = "粘贴内容为空"; return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("altare-paste.txt")
        try? trimmed.write(to: tmp, atomically: true, encoding: .utf8)
        let found = runExtractor(["--text", tmp.path])
        try? FileManager.default.removeItem(at: tmp)
        Task { await importFound(found, source: "粘贴文本") }
    }

    /// 只有 token 时，用 GET /api/tenants 自动反查 tenant
    private func discoverTenants(for token: String) async -> [String] {
        guard let url = URL(string: "https://console.altare.gg/api/tenants") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { $0["id"] as? String }
    }

    private func importFound(_ found: [FFAccount], source: String) async {
        guard !found.isEmpty else { return }
        var added = 0
        for item in found {
            var tenants: [String] = []
            if item.tenantId.isEmpty {
                tenants = await discoverTenants(for: item.token)
            } else {
                tenants = [item.tenantId]
            }
            for ten in tenants {
                if accounts.contains(where: { $0.token == item.token && $0.tenantId == ten }) { continue }
                accounts.append(Account(label: item.label, token: item.token, tenantId: ten))
                added += 1
            }
        }
        saveAccounts()
        if isRunning {
            for acc in accounts where acc.enabled && tasks[acc.id] == nil { startLoop(for: acc) }
        }
        log("从\(source)导入 \(added) 个新账号")
        if added == 0 { errorMessage = "发现的账号都已存在" }
    }
}
