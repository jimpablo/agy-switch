import Foundation

// 周额度的使用节奏（DESIGN §7.2）。
// 一周的额度如果平均地用，每天用 1/7（约 14%）。拿"现在实际还剩多少"和"按平均速度现在应该还剩多少"比，
// 就知道这个号用快了（后面几天会不够用）还是比平均进度多剩（剩下的到恢复时就作废了）。
// 纯计算，不推算额度数值本身：剩余永远是上次查到的数字，变的只是"应该剩多少"那条线。

public struct QuotaPace: Sendable, Equatable {
    public enum Level: Sendable, Equatable {
        /// 多剩：比平均进度多剩半天以上的量
        case ahead
        /// 正常：和平均进度相差不到半天
        case onTrack
        /// 超支：多用了半天以上的量
        case over
        /// 超支较多：多用了一天半以上的量，或者到恢复前每天能用的不到平均速度的一半。
        /// 后一条管快到恢复时的情况：只剩一天时差 1 天的量，剩余就已经见底了
        case farOver
    }

    /// 周额度的长度：从这一轮第一次使用起 7 天（恢复时间从第一次使用起固定，DESIGN §10.5）
    public static let period: TimeInterval = 7 * 86_400
    /// "正常"的范围：和平均进度相差不到半天
    static let onTrackDays = 0.5
    /// 超支一天半以上算"较多"
    static let farOverDays = 1.5
    /// 到恢复前每天能用的不到平均速度的这个比例，也算"较多"
    static let farOverRate = 0.5

    /// 实际剩余，0...1
    public let remaining: Double
    /// 按 7 天平均分配，现在应该剩多少，0...1（进度条上那条竖线的位置）
    public let expected: Double
    /// 离恢复还有几天（大于 0）
    public let daysLeft: Double

    /// 和平均进度差几天的量：正数是多剩，负数是超支。一天的量是周额度的 1/7
    public var days: Double { (remaining - expected) * 7 }

    /// 剩余平摊到恢复前，每天多少（周额度的比例）
    public var dailyBudget: Double { remaining / daysLeft }

    /// 到恢复前的速度是平均速度的几倍：1 = 正好，0.5 = 只能用平均速度的一半。
    /// 等于"实际剩余 / 应该剩余"（expected 大于 0，因为离恢复还有时间）
    public var rate: Double { remaining / expected }

    public var level: Level {
        let days = days
        if days >= Self.onTrackDays { return .ahead }
        if days > -Self.onTrackDays { return .onTrack }
        if days <= -Self.farOverDays || rate < Self.farOverRate { return .farOver }
        return .over
    }

    /// 周额度的节奏。只有"有剩余、还没到恢复时间"的周额度才算得出来：
    /// - 满额还没用过的没有恢复时间，这一轮还没开始；
    /// - 用完的看恢复倒计时就够了；
    /// - 恢复时间已经过了（"可能已恢复"），上次的数字已经作废。
    ///
    /// 用现在的时间算"应该剩多少"：没再用的号，剩余不变，竖线一天天往左走，多剩的越来越多，这和实际一致。
    public static func weekly(_ window: QuotaWindow, now: Date) -> QuotaPace? {
        guard window.kind == .weekly, window.status != .exhausted,
              let remaining = window.remainingFraction, let reset = window.reset else { return nil }
        let left = reset.date.timeIntervalSince(now)
        guard left > 0 else { return nil }
        // 网页的恢复时间是按"几天几小时"推算的，可能比 7 天多出一点点
        let expected = min(left / period, 1)
        return QuotaPace(remaining: min(max(remaining, 0), 1), expected: expected, daysLeft: left / 86_400)
    }

    /// 格子里的一行小字："多剩 2.6 天"、"节奏正常"、"超支 1.9 天"。
    /// 0.3.1 写的是"富余"，成员看截图会理解成"还有多的可以用"；"多剩"只说比平均进度多剩了多少（2026-12-11）
    public var text: String {
        switch level {
        case .ahead: "多剩 \(Self.dayText(days)) 天"
        case .onTrack: "节奏正常"
        case .over, .farOver: "超支 \(Self.dayText(days)) 天"
        }
    }

    /// 点开格子时的节奏说明。
    /// 只陈述数字，不劝人多用：用户管理家庭组成员共用的额度，会把截图发给成员看，
    /// "可以多用一些"、"每天可用 19%"这类话会让成员用得更快（用户反馈，2026-12-11）。
    /// 超支时的"要省着用"保留，它和用户的目的一致
    public var help: String {
        let first = "按 7 天平均分配，现在应剩 \(Self.percent(expected))，实际剩 \(Self.percent(remaining))。"
        let budget = "剩余平摊到恢复前是每天 \(Self.percent(dailyBudget))（平均速度是每天 14%）"
        return switch level {
        case .ahead: first + "\n比平均进度多剩约 \(Self.dayText(days)) 天的量；\(budget)。"
        case .onTrack: first + "\n和平均进度差不多；\(budget)。"
        case .over, .farOver: first + "\n多用了约 \(Self.dayText(days)) 天的量，要省着用；\(budget)。"
        }
    }

    /// 1.94 → "1.9"。String(format:) 不受系统区域设置影响，小数点总是 "."
    private static func dayText(_ days: Double) -> String {
        String(format: "%.1f", abs(days))
    }

    private static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }
}
