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
