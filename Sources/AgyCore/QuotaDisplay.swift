import Foundation

// 看板上的显示格式（DESIGN §1 "看板界面"）。
// 都是纯函数：输入数据，输出要显示的文字。放在 AgyCore 里，不打开 App 也能测试。

public enum QuotaDisplay {
    /// 一条额度的显示样式，界面据此选颜色。
    public enum Style: Sendable, Equatable {
        case normal
        /// 剩余不到 20%：橙色（只是颜色，不弹提醒）
        case low
        /// 已用完：红色
        case exhausted
        /// 暂不适用：灰色
        case notApplicable
    }

    public struct Remaining: Sendable, Equatable {
        public let text: String
        public let style: Style
        /// 进度条长度 0...1；nil = 不画进度条
        public let bar: Double?
    }

    static let lowThreshold = 0.2

    /// 剩余额度怎么显示。是否用完看说明文字（status），不看数字：页面上的百分比是四舍五入的。
    public static func remaining(_ window: QuotaWindow) -> Remaining {
        switch window.status {
        case .exhausted:
            return Remaining(text: "已用完", style: .exhausted, bar: 0)
        case .notApplicable:
            return Remaining(text: "暂不适用", style: .notApplicable, bar: nil)
        case .available:
            guard let fraction = window.remainingFraction else {
                return Remaining(text: "—", style: .normal, bar: nil)
            }
            let percent = Int((fraction * 100).rounded())
            let text: String
            if percent == 0 {
                text = "<1%"     // 还没用完，只是四舍五入成了 0%
            } else if percent == 100 && window.reset != nil {
                text = ">99%"    // 用过一点（有恢复时间），四舍五入成了 100%
            } else {
                text = "\(percent)%"
            }
            return Remaining(text: text, style: fraction < lowThreshold ? .low : .normal, bar: fraction)
        }
    }

    /// 距离恢复还有多久：`2d7h` / `4h23m` / `23m` / `<1m`。已经过了恢复时间就显示"可能已恢复"。
    /// 只是"距离保存的恢复时间还有多久"，额度数值本身不推算。
    public static func countdown(to date: Date, now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval > 0 else { return "可能已恢复" }
        let minutes = Int(interval) / 60   // 不足一分钟的部分舍去
        let days = minutes / 1_440
        let hours = minutes % 1_440 / 60
        let remainder = minutes % 60
        if days > 0 { return "\(days)d\(hours)h" }
        if hours > 0 { return "\(hours)h\(remainder)m" }
        if remainder > 0 { return "\(remainder)m" }
        return "<1m"
    }

    /// 查询于多久以前："刚刚"、"5 分钟前"、"16 小时前"、"3 天前"。
    public static func age(of date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date))) / 60
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        if minutes < 1_440 { return "\(minutes / 60) 小时前" }
        return "\(minutes / 1_440) 天前"
    }

    /// 额度的名字，例如 "Gemini 周"、"Claude/GPT 5 小时"。
    public static func label(group: String, kind: QuotaWindowKind) -> String {
        // switch 表达式（Swift 5.9 起）：switch 可以直接产生一个值
        let name = switch group {
        case "Gemini Models": "Gemini"
        case "Claude and GPT models": "Claude/GPT"
        default: group   // 认不出的组名原样显示
        }
        return "\(name) \(kind == .weekly ? "周" : "5 小时")"
    }

    // MARK: - 排序

    public enum SortOrder: String, CaseIterable, Sendable {
        /// 添加顺序
        case added
        /// Claude/GPT 周额度剩余从多到少
        case claudeWeekly
        /// Gemini 周额度剩余从多到少
        case geminiWeekly
    }

    /// 排序：当前登录的号永远在最前；其余按选定的顺序。一样多时保持添加顺序。
    public static func sorted(_ accounts: [Account], snapshots: SnapshotList, by order: SortOrder,
                              current: String?) -> [Account] {
        let current = current.map(AccountList.normalize)
        // Swift 的 sort 不保证"一样大的保持原来顺序"，所以带上原来的位置一起比较
        return accounts.enumerated().sorted { left, right in
            let leftIsCurrent = left.element.email == current
            let rightIsCurrent = right.element.email == current
            if leftIsCurrent != rightIsCurrent { return leftIsCurrent }

            let leftScore = score(left.element, snapshots: snapshots, order: order)
            let rightScore = score(right.element, snapshots: snapshots, order: order)
            if leftScore != rightScore { return leftScore > rightScore }
            return left.offset < right.offset
        }.map(\.element)
    }

    /// 排序用的分数：剩余比例；用完 -1；没查过 -2（排最后）。按添加顺序时都一样。
    private static func score(_ account: Account, snapshots: SnapshotList, order: SortOrder) -> Double {
        let group: String
        switch order {
        case .added: return 0
        case .claudeWeekly: group = "Claude and GPT models"
        case .geminiWeekly: group = "Gemini Models"
        }
        guard let weekly = snapshots.latest(for: account.email)?
            .groups.first(where: { $0.name == group })?
            .windows.first(where: { $0.kind == .weekly }) else {
            return -2
        }
        switch weekly.status {
        case .available: return weekly.remainingFraction ?? -2
        case .exhausted, .notApplicable: return -1
        }
    }

    // MARK: - 失败原因

    /// 查询失败时，给用户看的原因和下一步。
    public static func message(for error: any Error) -> String {
        switch error {
        case WebQuotaError.chromeOpenFailed:
            return "无法打开 Chrome。"
        case WebQuotaError.tabNotFound:
            return "没找到新打开的标签页，请稍后重试。"
        case WebQuotaError.panelNotOpen:
            return "额度面板没有打开：请先在该账号的 Chrome 里手动打开一次网页版 agy，完成首次设置。"
        case WebQuotaError.accountMismatch:
            return "页面上的账号不是这个邮箱：Chrome 里可能没有这个账号的 profile。"
        case WebQuotaError.page(.noQuotaInformation):
            return "页面显示没有额度信息。"
        case WebQuotaError.page:
            return "认不出页面内容，页面可能改版了。"
        case ChromeWindowError.webAreaMismatch:
            return "读取页面时范围判断异常，已放弃这次结果。"
        case CuaDriverError.notInstalled:
            return "没有找到 cua-driver，请先安装。"
        case CuaDriverError.commandFailed(_, let detail):
            return "cua-driver 出错（请确认 CuaDriver.app 在运行）：\(detail)"
        case CuaDriverError.toolError(let code):
            return "cua-driver 报错：\(code)"
        case CuaDriverError.invalidResponse:
            return "cua-driver 返回了无法识别的内容。"
        case CommandError.timedOut:
            return "操作超时，请稍后重试。"
        default:
            return "查询失败：\(error.localizedDescription)"
        }
    }
}
