import Foundation

// MARK: - 账号

/// 会员等级。由额度页的套餐说明文字自动识别，用户可以手动改（DESIGN §6.2）。
public enum Tier: String, Codable, Sendable, CaseIterable {
    case ultra5x
    case ultra20x
}

/// 登记在工具里的一个账号：只存邮箱和等级。
/// 不存 Chrome profile：打开页面时用 `--profile-email=<邮箱>`，由 Chrome 自己找到对应的 profile。
public struct Account: Codable, Sendable, Equatable, Identifiable {
    public var id: String { email }

    public let email: String
    /// 会员等级。还没设置时为 nil：第一次查到额度后，用页面识别出的等级填入（DESIGN §6.2）。
    public var tier: Tier?

    public init(email: String, tier: Tier? = nil) {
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

/// 额度什么时候恢复，以及这个时间有多可靠。
///
/// 把"时间"和"精度"放在同一个结构里，而不是拆成两个独立的可选字段：
/// 这样就不可能出现"没有时间、却有精度"这种自相矛盾的数据。
public struct ResetTime: Codable, Sendable, Equatable {
    public enum Precision: String, Codable, Sendable {
        /// 精确的时间点（来自本地 agy 的 `reset_time`）。
        case exact
        /// 由页面上的相对文字（如 "2 days, 14 hours"）加上查询时间推算，只精确到小时或分钟。
        case approximate
    }

    public let date: Date
    public let precision: Precision

    public init(date: Date, precision: Precision) {
        self.date = date
        self.precision = precision
    }
}

/// 一条额度，例如"Gemini 的周额度还剩 56%"。
public struct QuotaWindow: Codable, Sendable, Equatable {
    /// 这条额度现在能不能用。
    ///
    /// 由页面的说明文字判断，不看百分比：页面上的百分比是四舍五入的，
    /// 显示 0% 时可能还剩一点（说明文字是 "used some"），不能当成用完。
    public enum Status: String, Codable, Sendable {
        /// 自己还没用完（满额或用了一部分）。
        /// 5 小时额度用完时的周额度也是这个状态：网页照常显示它的百分比，
        /// "现在用不了"由同组的 5 小时额度体现（看板上把这一格变灰）。
        case available
        /// 已用完（"You have hit your weekly limit"）。
        case exhausted
        /// 暂不适用：周额度用完后，5 小时额度不再起作用（页面上没有百分比）。
        case notApplicable
    }

    public let kind: QuotaWindowKind
    /// 剩余比例，范围 0.0...1.0：网页上的 56% 存成 0.56，本地 agy 的 0.8554 原样保存。
    /// 统一存比例而不是整数百分比，是为了不丢掉本地 agy 给出的精度。
    /// 页面没给数字时为 nil（例如周额度用完后，5 小时额度那一行不显示百分比）。
    public let remainingFraction: Double?
    public let status: Status
    /// 页面上的原始说明文字，原样保存，方便核对。
    public let detail: String?
    /// 恢复时间。没有恢复时间时为 nil：
    /// 额度满着还没用过，或者说明文字里的时间是另一条额度的（两句 "does not currently apply"）。
    public let reset: ResetTime?

    public init(kind: QuotaWindowKind, remainingFraction: Double?, status: Status,
                detail: String?, reset: ResetTime?) {
        self.kind = kind
        self.remainingFraction = remainingFraction
        self.status = status
        self.detail = detail
        self.reset = reset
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
    /// 由页面套餐说明识别出的等级；认不出、或者来自本地 agy（没有套餐文字）时为 nil。
    /// 账号表里的等级以用户为准，两者不一致时界面提示（DESIGN §6.2）。
    public let detectedTier: Tier?
    public let groups: [QuotaGroup]

    public init(email: String, fetchedAt: Date, source: Source, plan: String?,
                detectedTier: Tier? = nil, groups: [QuotaGroup]) {
        self.email = email
        self.fetchedAt = fetchedAt
        self.source = source
        self.plan = plan
        self.detectedTier = detectedTier
        self.groups = groups
    }
}
