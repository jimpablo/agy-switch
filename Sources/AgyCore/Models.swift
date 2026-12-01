import Foundation

// MARK: - 账号

/// 会员等级。页面不会直接区分 5x / 20x，所以由用户手动选择。
public enum Tier: String, Codable, Sendable, CaseIterable {
    case ultra5x
    case ultra20x
}

/// 登记在工具里的一个账号：只存邮箱和等级。
/// 不存 Chrome profile：打开页面时用 `--profile-email=<邮箱>`，由 Chrome 自己找到对应的 profile。
public struct Account: Codable, Sendable, Equatable, Identifiable {
    public var id: String { email }

    public let email: String
    public var tier: Tier

    public init(email: String, tier: Tier) {
        self.email = email
        self.tier = tier
    }
}

// MARK: - 额度

/// 额度窗口的类型：周额度，或 5 小时额度。
public enum QuotaWindowKind: String, Codable, Sendable {
    case weekly
    case fiveHour
}

/// 一条额度，例如"Gemini 的周额度还剩 56%"。
public struct QuotaWindow: Codable, Sendable, Equatable {
    public let kind: QuotaWindowKind
    /// 剩余百分比 0...100。页面没给数字时为 nil
    /// （例如周额度用完后，5 小时额度那一行不显示百分比）。
    public let remainingPercent: Int?
    /// 页面上的原始说明文字，原样保存，方便核对。
    public let detail: String?
    /// 根据说明文字和查询时间推算出的大致恢复时间（精确到小时级）。
    public let approximateResetAt: Date?

    public init(kind: QuotaWindowKind, remainingPercent: Int?, detail: String?, approximateResetAt: Date?) {
        self.kind = kind
        self.remainingPercent = remainingPercent
        self.detail = detail
        self.approximateResetAt = approximateResetAt
    }
}

/// 一个模型分组，例如 "Gemini Models" 或 "Claude and GPT models"。
/// 同一组内的模型共用同一份周额度和 5 小时额度。
public struct QuotaGroup: Codable, Sendable, Equatable {
    public let name: String
    public let windows: [QuotaWindow]

    public init(name: String, windows: [QuotaWindow]) {
        self.name = name
        self.windows = windows
    }
}

/// 某个账号在某个时刻的一次查询结果（快照）。
/// 工具显示的永远是"上一次查询到的样子"，并标注查询时间。
public struct QuotaSnapshot: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable {
        /// 官方网页 antigravity.google.com 的额度页
        case web
        /// 本地 agy -p "/usage"（只能查当前登录的号）
        case agyCLI
    }

    public let email: String
    public let fetchedAt: Date
    public let source: Source
    /// 页面显示的套餐名，例如 "Google AI Ultra"。
    public let plan: String?
    public let groups: [QuotaGroup]

    public init(email: String, fetchedAt: Date, source: Source, plan: String?, groups: [QuotaGroup]) {
        self.email = email
        self.fetchedAt = fetchedAt
        self.source = source
        self.plan = plan
        self.groups = groups
    }
}
