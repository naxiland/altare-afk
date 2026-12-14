import Foundation
import AppKit

struct Account: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var label: String = ""
    var token: String = ""
    var tenantId: String = ""
    var baseURL: String = "https://console.altare.gg"
    var enabled: Bool = true
    var autoClaimDaily: Bool = false
}

struct AFKInfo: Codable {
    let activeCount: Int?
    let ratePerMinuteCents: Int?
    let plusMultiplier: Double?
    let partyMultiplier: Double?
    let estimatedPerMinuteCents: Int?
    let dailyCapCents: Int?
    let earnedTodayCents: Int?
    let remainingTodayCents: Int?
}

struct DailyInfo: Codable {
    let canClaim: Bool?
    let lastClaimISO: String?
    let currentStreak: Int?
    let nextStreak: Int?
    let totalRewardCents: Int?
}

struct RewardStatus: Codable {
    let daily: DailyInfo?
    let afk: AFKInfo?
}

struct FFAccount: Codable {
    let label: String
    let token: String
    let tenantId: String
}

struct UserProfile: Codable {
    let id: String?
    let email: String?
    let username: String?
    let discriminator: String?
    let tag: String?
    let discordId: String?
    let googleId: String?
    let avatarUrl: String?
}

struct MeResponse: Codable {
    let user: UserProfile?
}

struct TenantInfo: Codable {
    let id: String?
    let name: String?
    let creditsCents: Int?
}

struct TenantsResponse: Codable {
    let items: [TenantInfo]?
}

// MARK: - 服务器（app）状态

/// Altare 服务器条目的子集，只取监控需要的字段
struct ServerItem: Codable {
    let id: String
    let name: String?
    let shortId: String?
    let memoryMb: Int?
    let diskMb: Int?
    let cpuPercent: Int?
    let lastActivity: LastActivity?

    struct LastActivity: Codable {
        let action: String?
        let createdAt: String?
    }
}

struct ServersResponse: Codable {
    let items: [ServerItem]?
}

/// 服务器详情：拿节点主机名和端口
struct ServerDetails: Codable {
    let ip: String?
    let node: Node?
    let location: Location?

    struct Node: Codable {
        let id: Int?
        let name: String?
        let fqdn: String?
    }

    struct Location: Codable {
        let id: Int?
        let slug: String?
        let name: String?
    }
}

/// 运行时状态：优先用 TCP/UDP 探活的结果
enum ServerRuntime: Equatable {
    case unknown          // 还没探测
    case checking         // 正在探测
    case running          // 端口在听，节点可用
    case stopped          // 端口无人监听
    case unreachable      // 主机整个不通（IP 被墙或节点宕机）

    var label: String {
        switch self {
        case .unknown: return "未知"
        case .checking: return "探测中"
        case .running: return "运行中"
        case .stopped: return "已停止"
        case .unreachable: return "不可达"
        }
    }
}

/// 一台服务器的完整监控快照
struct ServerSnapshot: Equatable {
    var serverId: String
    var name: String
    var host: String
    var port: Int
    var nodeName: String
    var locationName: String
    var runtime: ServerRuntime = .unknown
    var lastChecked: Date?
    var lastError: String?
    /// 探测到停止后自动拉起的时间，避免频繁重启
    var lastAutoStart: Date?
    /// 本次停止开始的时间，用于判断持续多久
    var stoppedSince: Date?

    var address: String { port > 0 ? "\(host):\(port)" : host }
}

func avatarImage(from uri: String?) -> NSImage? {
    guard let uri, let comma = uri.firstIndex(of: ",") else { return nil }
    let encoded = String(uri[uri.index(after: comma)...])
    guard let data = Data(base64Encoded: encoded) else { return nil }
    return NSImage(data: data)
}

/// 接口里的金额字段单位是“分”，网站显示的是主单位（1 主单位 = 100 分）
func creditsText(_ cents: Int?) -> String {
    String(format: "%.2f", Double(cents ?? 0) / 100.0)
}
