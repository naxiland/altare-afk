import Foundation
import SwiftUI

@MainActor
final class Store: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var status: [UUID: RewardStatus] = [:]
    @Published var profiles: [UUID: UserProfile] = [:]
    /// 落盘的头像/昵称缓存：接口拉不到时用它显示，避免退回浏览器标识
    @Published var cachedProfiles: [UUID: CachedProfile] = [:]
    @Published var tenants: [UUID: TenantInfo] = [:]
    @Published var stateText: [UUID: String] = [:]
    @Published var lastBeat: [UUID: Date] = [:]
    @Published var logs: [String] = []
    @Published var isRunning: Bool = true
    @Published var errorMessage: String?

    // MARK: - 服务器监控

    /// 每台服务器的最新状态，key 为 serverId
    @Published var servers: [UUID: [ServerSnapshot]] = [:]
    /// 服务器监控开关
    @Published var monitorServers: Bool =
        UserDefaults.standard.object(forKey: "monitorServers") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(monitorServers, forKey: "monitorServers")
            if monitorServers { startServerMonitor() } else { serverMonitorTask?.cancel() }
        }
    }
    /// 探测到掉线后自动重启
    @Published var autoRestartServers: Bool =
        UserDefaults.standard.object(forKey: "autoRestartServers") as? Bool ?? false {
        didSet { UserDefaults.standard.set(autoRestartServers, forKey: "autoRestartServers") }
    }
    /// 探活间隔（秒）
    @Published var serverPollSeconds: Int =
        UserDefaults.standard.object(forKey: "serverPollSeconds") as? Int ?? 60 {
        didSet { UserDefaults.standard.set(serverPollSeconds, forKey: "serverPollSeconds") }
    }
    private var serverMonitorTask: Task<Void, Never>?
    /// 每个 serverId 上次自动拉起的时间，防止死循环重启
    private var lastAutoStart: [String: Date] = [:]
    /// 上次尝试从浏览器刷新凭证的时间，避免频繁扫描磁盘
    private var lastBrowserRefresh: [UUID: Date] = [:]
    /// 定时同步凭证的后台任务
    private var tokenSyncTask: Task<Void, Never>?
    /// 是否启用自动同步（可在设置里关闭）
    @Published var autoSyncTokens: Bool =
        UserDefaults.standard.object(forKey: "autoSyncTokens") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoSyncTokens, forKey: "autoSyncTokens")
            if autoSyncTokens { startTokenSync() } else { tokenSyncTask?.cancel() }
        }
    }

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
    /// 本地缓存的账号资料（昵称/头像），接口拉不到时用它兜底显示
    private var profilesCacheFile: URL {
        directory.appendingPathComponent("profiles-cache.json")
    }
    /// 本地缓存的服务器列表（含地址/端口），接口 403/超时时用它兜底显示
    private var serversCacheFile: URL {
        directory.appendingPathComponent("servers-cache.json")
    }

    init() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        loadAccounts()
        // 先用上次成功拿到的资料填上，避免启动时闪成浏览器标识
        cachedProfiles = loadProfileCache()
        for (id, cached) in cachedProfiles {
            profiles[id] = cached.asUserProfile
        }
        // 服务器列表同样先用上次成功的数据，避免接口 403 时面板直接少一台
        let cachedServers = loadServersCache()
        for (id, list) in cachedServers where !list.isEmpty {
            servers[id] = list
        }
        // 只有首次运行（配置文件不存在）才迁移旧 launchd 配置；
        // 用户主动删空账号后不应再自动加回来
        if accounts.isEmpty && !FileManager.default.fileExists(atPath: accountsFile.path) {
            migrateLegacyConfig()
        }
        dedupeAccounts()
        log("已加载 \(accounts.count) 个账号")
        if autoSyncTokens { startTokenSync() }
        // 启动自检：确认打包的提取脚本在 App 环境下能正常运行
        let probe = runExtractor(["--browsers"])
        log("浏览器扫描自检: 发现 \(probe.count) 个账号")
        if probe.isEmpty {
            log("提示: 若浏览器已登录却扫不到，请重新勾选完全磁盘访问权限（App 更新后授权会失效）")
        }
        errorMessage = nil
        startAll()
        if monitorServers { startServerMonitor() }
    }

    // MARK: - 持久化

    private func loadAccounts() {
        guard let data = try? Data(contentsOf: accountsFile),
              let decoded = try? JSONDecoder().decode([Account].self, from: data) else { return }
        accounts = decoded
    }

    /// 读取上次成功获取的账号资料，作为接口失败时的兜底
    private func loadProfileCache() -> [UUID: CachedProfile] {
        guard let data = try? Data(contentsOf: profilesCacheFile),
              let decoded = try? JSONDecoder().decode([String: CachedProfile].self, from: data) else {
            return [:]
        }
        var result: [UUID: CachedProfile] = [:]
        for (key, value) in decoded {
            if let id = UUID(uuidString: key) { result[id] = value }
        }
        return result
    }

    private func saveProfileCache() {
        var raw: [String: CachedProfile] = [:]
        for (id, cached) in cachedProfiles where hasCachedDisplay(cached) {
            raw[id.uuidString] = cached
        }
        // 已删除账号的缓存没有意义，直接丢弃
        let alive = Set(accounts.map { $0.id })
        raw = raw.filter { UUID(uuidString: $0.key).map(alive.contains) ?? false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(raw) {
            try? data.write(to: profilesCacheFile, options: .atomic)
        }
    }

    /// 读取上次成功获取的服务器列表，作为接口失败时的兜底
    private func loadServersCache() -> [UUID: [ServerSnapshot]] {
        guard let data = try? Data(contentsOf: serversCacheFile),
              let decoded = try? JSONDecoder().decode([String: [ServerSnapshot]].self, from: data) else {
            return [:]
        }
        var result: [UUID: [ServerSnapshot]] = [:]
        for (key, value) in decoded {
            if let id = UUID(uuidString: key) { result[id] = value }
        }
        return result
    }

    private func saveServersCache() {
        var raw: [String: [ServerSnapshot]] = [:]
        for (id, list) in servers where !list.isEmpty {
            raw[id.uuidString] = list
        }
        let alive = Set(accounts.map { $0.id })
        raw = raw.filter { UUID(uuidString: $0.key).map(alive.contains) ?? false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(raw) {
            try? data.write(to: serversCacheFile, options: .atomic)
        }
    }

    private func hasCachedDisplay(_ p: CachedProfile) -> Bool {
        let t = p.tag ?? ""
        let u = p.username ?? ""
        let a = p.avatarUrl ?? ""
        return !t.isEmpty || !u.isEmpty || !a.isEmpty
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

    /// 拖拽排序：把账号从 source 移到 destination，并持久化
    func moveAccount(_ id: UUID, to targetID: UUID) {
        guard let from = accounts.firstIndex(where: { $0.id == id }),
              let to = accounts.firstIndex(where: { $0.id == targetID }),
              from != to else { return }
        let item = accounts.remove(at: from)
        accounts.insert(item, at: to)
        saveAccounts()
    }

    /// 启动时清理同 tenant 的重复记录，保留最后添加的一条
    func dedupeAccounts() {
        var seen = Set<String>()
        var stale: [UUID] = []
        for acc in accounts.reversed() {
            if seen.contains(acc.tenantId) { stale.append(acc.id) }
            else { seen.insert(acc.tenantId) }
        }
        guard !stale.isEmpty else { return }
        for id in stale {
            tasks[id]?.cancel()
            tasks.removeValue(forKey: id)
            status.removeValue(forKey: id)
            stateText.removeValue(forKey: id)
            profiles.removeValue(forKey: id)
            tenants.removeValue(forKey: id)
        }
        accounts.removeAll { stale.contains($0.id) }
        saveAccounts()
        log("清理了 \(stale.count) 条重复账号记录")
    }

    func removeAccount(_ id: UUID) {
        tasks[id]?.cancel()
        tasks.removeValue(forKey: id)
        accounts.removeAll { $0.id == id }
        status.removeValue(forKey: id)
        stateText.removeValue(forKey: id)
        lastBeat.removeValue(forKey: id)
        cachedProfiles.removeValue(forKey: id)
        servers.removeValue(forKey: id)
        saveAccounts()
        saveProfileCache()
        saveServersCache()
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
        // 幂等：重复事件不回滚状态
        guard isRunning != running else { return }
        isRunning = running
        if running { startAll() } else { stopAll() }
        // 同步每个账号的显示状态，否则副标题仍写着“运行中”，看不出暂停生效了
        if !running {
            for acc in accounts { stateText[acc.id] = "已暂停" }
        } else {
            for acc in accounts where acc.enabled {
                if stateText[acc.id] == "已暂停" { stateText[acc.id] = "启动中" }
            }
        }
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

    // MARK: - 服务器监控

    /// 启动服务器监控循环
    func startServerMonitor() {
        serverMonitorTask?.cancel()
        guard monitorServers else { return }
        serverMonitorTask = Task { [weak self] in
            guard let self else { return }
            // 先让 AFK 主循环跑起来，避免同一瞬间抢请求
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while !Task.isCancelled {
                await self.refreshAllServers()
                let interval = UInt64(max(15, self.serverPollSeconds)) * 1_000_000_000
                try? await Task.sleep(nanoseconds: interval)
            }
        }
    }

    /// 刷新所有账号下的服务器列表 + 探活
    func refreshAllServers() async {
        let snapshot = accounts.filter { $0.enabled }
        guard !snapshot.isEmpty else { return }
        // 各账号并行拉取：单次列表请求可能要 30~60 秒，串行会等太久
        await withTaskGroup(of: Void.self) { group in
            for acc in snapshot {
                group.addTask { @MainActor in
                    await self.refreshServers(for: acc)
                }
            }
            await group.waitForAll()
        }
    }

    /// 拉取某账号的服务器列表并逐个探活
    func refreshServers(for acc: Account) async {
        var items: [ServerItem] = []
        var lastError = ""
        // Altare 的列表接口偶尔要 30~60 秒，重试两次，别因为一次超时就显示失败
        for attempt in 1...3 {
            let (code, data) = await getRaw(acc, "/api/tenants/\(acc.tenantId)/servers", timeout: 60)
            if code == 200, let data,
               let list = try? JSONDecoder().decode(ServersResponse.self, from: data),
               let got = list.items {
                items = got
                lastError = ""
                break
            }
            lastError = code == 0 ? "请求超时" : "HTTP \(code)"
            if attempt < 3 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
        }
        if !lastError.isEmpty {
            log("[\(acc.label)] 服务器列表获取失败: \(lastError)（使用本地缓存显示）")
            // 接口失败（403 设备验证 / 超时）时保留上次成功的列表，别把节点从面板抹掉
            if let cached = servers[acc.id], !cached.isEmpty {
                servers[acc.id] = cached
            }
            return
        }
        // 首次拿到列表时打一条日志，方便确认监控已生效
        if (servers[acc.id] ?? []).isEmpty {
            log("[\(acc.label)] 发现 \(items.count) 台服务器")
        }

        var result: [ServerSnapshot] = []
        for item in items {
            // 复用已有快照，保留上次探测结果，避免界面闪成“未知”
            var snap = servers[acc.id]?.first(where: { $0.serverId == item.id })
                ?? ServerSnapshot(serverId: item.id,
                                  name: item.name ?? "未命名",
                                  host: "",
                                  port: 0,
                                  nodeName: "",
                                  locationName: "")
            snap.name = item.name ?? snap.name

            // 拿地址（只取一次，失败就沿用旧值）
            if snap.host.isEmpty || snap.port == 0 {
                if let detail = await fetchDetails(acc, serverId: item.id) {
                    snap.host = detail.host
                    snap.port = detail.port
                    snap.nodeName = detail.nodeName
                    snap.locationName = detail.locationName
                }
            }
            result.append(snap)
        }

        // 先发布带地址的列表，让界面立刻有内容
        servers[acc.id] = result

        // 再逐个探活（并发，快）
        var probed: [ServerSnapshot] = []
        for var snap in result {
            guard !snap.host.isEmpty, snap.port > 0 else {
                snap.runtime = .unknown
                probed.append(snap)
                continue
            }
            snap.runtime = .checking
            probed.append(snap)
        }
        servers[acc.id] = probed

        var final: [ServerSnapshot] = []
        for var snap in probed {
            guard !snap.host.isEmpty, snap.port > 0 else { final.append(snap); continue }
            let state = await Self.probe(host: snap.host, port: snap.port)
            snap.runtime = state
            snap.lastChecked = Date()
            if state == .running {
                if snap.stoppedSince != nil {
                    log("[\(acc.label)] \(snap.name) 已恢复在线")
                }
                snap.stoppedSince = nil
            } else if state == .stopped {
                if snap.stoppedSince == nil {
                    snap.stoppedSince = Date()
                    log("[\(acc.label)] \(snap.name) 检测到停止（\(snap.address)）")
                }
                // 自动重启：仅当探测到“端口无监听”时触发，且有冷却时间
                if autoRestartServers, shouldAutoStart(snap.serverId) {
                    lastAutoStart[snap.serverId] = Date()
                    snap.lastAutoStart = Date()
                    let ok = await powerServer(acc, serverId: snap.serverId, signal: "start")
                    log("[\(acc.label)] \(snap.name) 掉线，自动重启\(ok ? "已发出" : "失败")")
                    snap.runtime = ok ? .checking : .stopped
                }
            }
            final.append(snap)
        }
        servers[acc.id] = final
        saveServersCache()
    }

    /// 自动重启冷却：5 分钟内只拉一次
    private func shouldAutoStart(_ serverId: String) -> Bool {
        guard let last = lastAutoStart[serverId] else { return true }
        return Date().timeIntervalSince(last) > 300
    }

    /// 通用 GET（自定义超时 + 不走缓存），返回 (状态码, 数据)
    private func getRaw(_ acc: Account, _ path: String, timeout: TimeInterval = 20) async -> (Int, Data?) {
        let base = acc.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + path) else { return (0, nil) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        req.setValue("Bearer \(acc.token)", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            return (0, nil)
        }
    }

    /// 取服务器详情（节点地址 + 端口）
    private func fetchDetails(_ acc: Account, serverId: String) async -> (host: String, port: Int, nodeName: String, locationName: String)? {
        let (code, data) = await getRaw(acc, "/api/tenants/\(acc.tenantId)/servers/\(serverId)/details", timeout: 45)
        guard code == 200, let data,
              let d = try? JSONDecoder().decode(ServerDetails.self, from: data) else { return nil }
        // ip 形如 "nl-ams01.altare.global:25587"
        var host = d.node?.fqdn ?? ""
        var port = 0
        if let ip = d.ip, !ip.isEmpty {
            let parts = ip.split(separator: ":")
            if parts.count == 2 {
                host = String(parts[0])
                port = Int(parts[1]) ?? 0
            } else {
                host = ip
            }
        }
        return (host, port, d.node?.name ?? "", d.location?.name ?? "")
    }

    /// 电源操作：signal 支持 start / stop / restart / kill
    @discardableResult
    func powerServer(_ acc: Account, serverId: String, signal: String) async -> Bool {
        let base = acc.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/tenants/\(acc.tenantId)/servers/\(serverId)/power") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("Bearer \(acc.token)", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["signal": signal])
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    /// 手动启动某台服务器（界面按钮调用）
    func startServer(accountId: UUID, serverId: String) {
        guard let acc = accounts.first(where: { $0.id == accountId }) else { return }
        guard let snap = servers[accountId]?.first(where: { $0.serverId == serverId }) else { return }
        Task {
            let ok = await powerServer(acc, serverId: serverId, signal: "start")
            log("[\(acc.label)] 手动启动 \(snap.name): \(ok ? "已发出" : "失败")")
            if ok {
                // 给容器一点启动时间再探活
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                await refreshServers(for: acc)
            }
        }
    }

    /// 手动重启某台服务器
    func restartServer(accountId: UUID, serverId: String) {
        guard let acc = accounts.first(where: { $0.id == accountId }) else { return }
        guard let snap = servers[accountId]?.first(where: { $0.serverId == serverId }) else { return }
        Task {
            let ok = await powerServer(acc, serverId: serverId, signal: "restart")
            log("[\(acc.label)] 手动重启 \(snap.name): \(ok ? "已发出" : "失败")")
            if ok {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                await refreshServers(for: acc)
            }
        }
    }

    /// 探活：UDP 探测（hysteria2 走 UDP，最贴近真实使用）
    /// 关键：必须绑定物理网卡，否则 Clash 的 TUN 会把 ICMP 吞掉，导致无法区分“在听”和“没在听”
    nonisolated static func probe(host: String, port: Int) async -> ServerRuntime {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: probeSync(host: host, port: port))
            }
        }
    }

    /// 枚举有 IPv4 地址的物理接口（排除 TUN、回环、桥接等虚拟接口）
    nonisolated private static func physicalInterfaces() -> [UInt32] {
        var out: [UInt32] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return out }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let name = String(cString: p.pointee.ifa_name)
            if p.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_INET),
               !name.hasPrefix("utun"), !name.hasPrefix("lo"),
               !name.hasPrefix("gif"), !name.hasPrefix("stf"),
               !name.hasPrefix("bridge"), !name.hasPrefix("awdl"),
               !name.hasPrefix("llw"), !name.hasPrefix("anpi") {
                let idx = if_nametoindex(name)
                if idx > 0 { out.append(idx) }
            }
            ptr = p.pointee.ifa_next
        }
        return out
    }

    nonisolated private static func probeSync(host: String, port: Int) -> ServerRuntime {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil,
                             ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let info = res else {
            return .unreachable
        }
        defer { freeaddrinfo(res) }
        var addr = sockaddr_in()
        memcpy(&addr, info.pointee.ai_addr, MemoryLayout<sockaddr_in>.size)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)

        // 依次尝试各物理接口；只要有一个能收到 ICMP 就足够判定
        let candidates = physicalInterfaces()
        var sawTimeout = false
        var sawUnreachable = false

        for iface in candidates {
            let fd = socket(AF_INET, SOCK_DGRAM, 0)
            if fd < 0 { continue }
            var bound = iface
            setsockopt(fd, IPPROTO_IP, 25 /* IP_BOUND_IF */, &bound,
                       socklen_t(MemoryLayout<UInt32>.size))
            var tv = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            let rc = withUnsafePointer(to: &addr) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if rc != 0 { close(fd); continue }

            var payload = [UInt8](repeating: 0, count: 48)
            let sent = send(fd, &payload, payload.count, 0)
            if sent <= 0 { close(fd); continue }

            var buf = [UInt8](repeating: 0, count: 64)
            errno = 0
            let n = recv(fd, &buf, buf.count, 0)
            let e = errno
            close(fd)

            if n > 0 { return .running }
            if e == ECONNREFUSED { return .stopped }        // 主机在，端口没人听
            if e == EAGAIN || e == EWOULDBLOCK { sawTimeout = true; continue }
            if e == EHOSTUNREACH || e == ENETUNREACH { sawUnreachable = true; continue }
        }

        // 超时有两种可能：服务端在听（QUIC 不回垃圾包）或整台主机被墙。
        // 用 ICMP 区分：ping 不通 = 主机不可达；ping 通 = 端口在听。
        if sawTimeout {
            return icmpReachable(host: host) ? .running : .unreachable
        }
        if sawUnreachable { return .unreachable }
        return .unknown
    }

    /// 用系统 ping 做一次 ICMP 可达性判断。
    /// 发 3 个包：单个包在跨洋链路上有概率丢失，只发 1 个会把正常节点误判成不可达。
    nonisolated private static func icmpReachable(host: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ping")
        process.arguments = ["-c", "3", "-W", "1500", host]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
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

                let (code, data) = await self.request(current, "POST", "/afk/heartbeat")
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
                    // 403 不一定是凭证失效，服务端会给出具体业务原因
                    if let apiError = Self.apiErrorCode(from: data) {
                        self.stateText[current.id] = Self.friendlyReason(apiError)
                        self.log("[\(current.label)] \(Self.friendlyReason(apiError))（\(apiError)）")
                        delay = 300            // 业务限制，低频重试即可
                    } else {
                        self.stateText[current.id] = "凭证失效"
                        self.log("[\(current.label)] 凭证失效 HTTP \(code)")
                        self.tryRefreshFromBrowser(for: current)
                        delay = backoff
                        backoff = min(backoff * 2, 300)
                    }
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

    /// token 失效时尝试从浏览器读取最新凭证（5 分钟内只尝试一次）
    private func tryRefreshFromBrowser(for account: Account) {
        let now = Date()
        if let last = lastBrowserRefresh[account.id],
           now.timeIntervalSince(last) < 300 {
            return
        }
        lastBrowserRefresh[account.id] = now

        let found = runExtractor(["--browsers"])
        guard let match = found.first(where: {
            $0.tenantId == account.tenantId && $0.token != account.token
        }) else {
            log("[\(account.label)] 凭证已失效，请在浏览器重新登录 console.altare.gg")
            return
        }

        guard let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[idx].token = match.token
        saveAccounts()
        log("[\(account.label)] 已从 \(match.label) 更新凭证")
    }

    /// 从错误响应里取出业务错误码
    private static func apiErrorCode(from data: Data?) -> String? {
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = obj["code"] as? String else { return nil }
        return code
    }

    /// 把业务错误码翻译成界面文案
    private static func friendlyReason(_ code: String) -> String {
        switch code {
        case "ECONOMY_LOCKED": return "未绑定 Discord"
        case "FORBIDDEN": return "无权限"
        default: return "受限（\(code)）"
        }
    }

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

    private func requestRaw(_ acc: Account, _ path: String, ignoreCache: Bool = false) async -> (Int, Data?) {
        let base = acc.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + path) else { return (0, nil) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("Bearer \(acc.token)", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if ignoreCache {
            req.cachePolicy = .reloadIgnoringLocalCacheData
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            return (0, nil)
        }
    }

    private func fetchProfile(_ acc: Account) async {
        let (code, data) = await requestRaw(acc, "/api/user/me", ignoreCache: true)
        guard code == 200, let data,
              let me = try? JSONDecoder().decode(MeResponse.self, from: data),
              let user = me.user else {
            log("[\(acc.label)] 资料获取失败 HTTP \(code)（使用本地缓存显示）")
            // 用缓存兜底：即使本次没拉到，也保留上次成功的昵称/头像
            if let cached = cachedProfiles[acc.id] {
                profiles[acc.id] = cached.asUserProfile
            }
            return
        }
        // 拿到有效资料才覆盖缓存，防止空响应把旧资料冲掉
        if hasProfileDisplay(user) {
            profiles[acc.id] = user
            cachedProfiles[acc.id] = CachedProfile(from: user)
            saveProfileCache()
        } else if let cached = cachedProfiles[acc.id] {
            profiles[acc.id] = cached.asUserProfile
        } else {
            profiles[acc.id] = user
        }
        log("[\(accountLabel(acc))] 资料: \(user.tag ?? user.username ?? user.email ?? user.id ?? "")")
    }

    private func hasProfileDisplay(_ p: UserProfile) -> Bool {
        let t = p.tag ?? ""
        let u = p.username ?? ""
        let a = p.avatarUrl ?? ""
        return !t.isEmpty || !u.isEmpty || !a.isEmpty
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

    /// 在后台线程执行提取脚本，避免阻塞 UI
    nonisolated private static func scan(_ args: [String]) -> (accounts: [FFAccount], raw: String, failed: Bool) {
        guard let script = Bundle.main.url(forResource: "extract_accounts", withExtension: "py") else {
            return ([], "找不到提取脚本", true)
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
            return ([], "无法运行提取脚本: \(error.localizedDescription)", true)
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let raw = String(data: output, encoding: .utf8) ?? ""
        guard let found = try? JSONDecoder().decode([FFAccount].self, from: output) else {
            return ([], raw, true)
        }
        return (found, raw, false)
    }

    /// 后台扫描并回到主线程
    private func scanInBackground(_ args: [String]) async -> [FFAccount] {
        let result = await Task.detached(priority: .utility) {
            Store.scan(args)
        }.value
        if result.failed && result.accounts.isEmpty && !result.raw.isEmpty {
            log("提取器原始输出: \(String(result.raw.prefix(800)))")
        }
        return result.accounts
    }

    /// 重新拉取所有账号的资料与状态（头像 / 昵称 / 余额 / 积分）
    func refreshAllProfiles() async {
        for acc in accounts where acc.enabled {
            await fetchProfile(acc)
            await fetchTenant(acc)
            await refreshStatus(acc)
        }
    }

    /// 定时从浏览器同步凭证（token 没有刷新接口，只能跟随浏览器会话）
    private func startTokenSync() {
        tokenSyncTask?.cancel()
        tokenSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000)  // 30 分钟
                guard let self, self.autoSyncTokens, self.isRunning else { continue }
                await self.syncTokensOnce()
            }
        }
    }

    /// 比对浏览器里的 token，有变化就更新
    @discardableResult
    func syncTokensOnce() async -> Int {
        let found = await scanInBackground(["--browsers"])
        guard !found.isEmpty else { return 0 }
        var changed = 0
        for item in found where !item.tenantId.isEmpty {
            guard let idx = accounts.firstIndex(where: { $0.tenantId == item.tenantId }),
                  accounts[idx].token != item.token else { continue }
            accounts[idx].token = item.token
            changed += 1
            let id = accounts[idx].id
            tasks[id]?.cancel()
            tasks.removeValue(forKey: id)
            if accounts[idx].enabled && isRunning { startLoop(for: accounts[idx]) }
            await fetchProfile(accounts[idx])
            log("[\(accounts[idx].label)] 已同步最新凭证")
        }
        if changed > 0 { saveAccounts() }
        return changed
    }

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
        let found = runExtractor(["--browsers", "--resolve"])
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
        var updated = 0

        // 先解析出 (tenant, token) 对
        var resolved: [(label: String, token: String, tenant: String)] = []
        for item in found {
            let tenants = item.tenantId.isEmpty
                ? await discoverTenants(for: item.token)
                : [item.tenantId]
            for ten in tenants where !ten.isEmpty {
                resolved.append((item.label, item.token, ten))
            }
        }

        // 以 tenant 为账号唯一标识：已有则更新凭证，避免同账号重复入库
        for entry in resolved {
            if let idx = accounts.firstIndex(where: { $0.tenantId == entry.tenant }) {
                if accounts[idx].token != entry.token {
                    accounts[idx].token = entry.token
                    updated += 1
                    // 换了新凭证，重启该账号的循环
                    tasks[accounts[idx].id]?.cancel()
                    tasks.removeValue(forKey: accounts[idx].id)
                }
                continue
            }
            accounts.append(Account(label: entry.label,
                                    token: entry.token,
                                    tenantId: entry.tenant))
            added += 1
        }

        // 同一 tenant 存在多条记录时，保留最新添加的那条
        var seenTenants = Set<String>()
        var staleIDs: [UUID] = []
        for acc in accounts.reversed() {
            if seenTenants.contains(acc.tenantId) {
                staleIDs.append(acc.id)
            } else {
                seenTenants.insert(acc.tenantId)
            }
        }
        if !staleIDs.isEmpty {
            for id in staleIDs {
                tasks[id]?.cancel()
                tasks.removeValue(forKey: id)
                status.removeValue(forKey: id)
                stateText.removeValue(forKey: id)
                profiles.removeValue(forKey: id)
                tenants.removeValue(forKey: id)
            }
            accounts.removeAll { staleIDs.contains($0.id) }
            log("清理了 \(staleIDs.count) 条重复账号记录")
        }

        saveAccounts()
        if isRunning {
            for acc in accounts where acc.enabled && tasks[acc.id] == nil { startLoop(for: acc) }
        }

        // 扫描属于全量同步：头像、昵称、余额都可能变过
        await refreshAllProfiles()

        if added > 0 || updated > 0 || !staleIDs.isEmpty {
            var parts: [String] = []
            if added > 0 { parts.append("新增 \(added)") }
            if updated > 0 { parts.append("更新 \(updated)") }
            log("从\(source)\(parts.joined(separator: "，"))个账号")
        } else {
            errorMessage = "所有账号都已是最新，无需导入"
        }
    }
}
