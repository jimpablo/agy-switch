import Foundation

// 看板上的显示格式（DESIGN §7）。
// 都是纯函数：输入数据，输出要显示的文字。放在 AgyCore 里，不打开 App 也能测试。

public enum QuotaDisplay {
    /// 一条额度的显示样式，界面据此选颜色。
    public enum Style: Sendable, Equatable {
        case normal
        /// 周额度超支（QuotaPace.Level.over）：黄色
        case tight
        /// 剩余不到 20%，或者周额度超支较多（QuotaPace.Level.farOver）：橙色（只是颜色，不弹提醒）
        case low
        /// 已用完：红色
        case exhausted
        /// 现在用不了：灰色。"暂不适用"，或者同组另一条额度用完了（数字照常显示）
        case dimmed
    }

    public struct Remaining: Sendable, Equatable {
        /// "56%"、"已用完"、"暂不适用" 或 "—"
        public let text: String
        public let style: Style
        /// 进度条长度 0...1；nil = 不画进度条
        public let bar: Double?
        /// text 是百分比
        public let isPercent: Bool

        /// 界面上的写法：百分比写成"剩余 56%"，其他原样
        public var label: String { isPercent ? "剩余 \(text)" : text }
    }

    static let lowThreshold = 0.2

    /// 剩余额度怎么显示。是否用完看说明文字（status），不看数字：页面上的百分比是四舍五入的。
    /// 数字和官方网页一样，只显示四舍五入后的整数：网页显示 100% 我们也显示 100%，
    /// 不再用 ">99%" / "<1%"。"已经用过一点"由旁边的恢复倒计时体现。本地 agy 给的是精确小数，同样四舍五入，两种来源一致。
    ///
    /// `blocked`：同组另一条额度用完了（见 `Column.isBlocked`）。数字照常显示，只是变灰。
    /// `pace`：周额度的使用节奏。有节奏时按节奏选颜色，不再看"不到 20%"：
    /// 还剩 15% 但明天就恢复，按平均速度够用，是绿色；还剩 60% 但才过了半天，已经用快了，是橙色。
    public static func remaining(_ window: QuotaWindow, blocked: Bool = false, pace: QuotaPace? = nil) -> Remaining {
        switch window.status {
        case .exhausted:
            return Remaining(text: "已用完", style: .exhausted, bar: 0, isPercent: false)
        case .notApplicable:
            // 周额度用完时的 5 小时额度：页面上没有百分比
            guard let fraction = window.remainingFraction else {
                return Remaining(text: "暂不适用", style: .dimmed, bar: nil, isPercent: false)
            }
            // 有百分比就照常显示，变灰：0.2.5 把"5 小时额度用完时的周额度"存成了带百分比的 notApplicable，
            // 本地 agy 的 disabled 也可能带着数字
            return Remaining(text: percent(fraction), style: .dimmed, bar: fraction, isPercent: true)
        case .available:
            guard let fraction = window.remainingFraction else {
                return Remaining(text: "—", style: .normal, bar: nil, isPercent: false)
            }
            let style: Style = if blocked {
                .dimmed
            } else if let pace {
                switch pace.level {
                case .ahead, .onTrack: .normal
                case .over: .tight
                case .farOver: .low
                }
            } else {
                fraction < lowThreshold ? .low : .normal
            }
            return Remaining(text: percent(fraction), style: style, bar: fraction, isPercent: true)
        }
    }

    /// 0.56 → "56%"（四舍五入到整数）
    private static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    /// 距离恢复还有多久：`2d7h` / `4h23m` / `23m` / `<1m`。已经过了恢复时间就显示"可能已恢复"。
    /// 只是"距离保存的恢复时间还有多久"，额度数值本身不推算。
    ///
    /// 四舍五入到显示的最小单位（有天数时到小时，否则到分钟），不是直接舍去零头。
    /// 网页的恢复时间存成"查询时间 + 5 days, 4 hours"，刚查完几秒就只剩 5 天 3 小时 59 分多；
    /// 舍去零头会显示 5d3h，比网页上的少 1 小时。四舍五入后刚刷新时和网页一致（2026-12-12 用户发现）。
    public static func countdown(to date: Date, now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval > 0 else { return "可能已恢复" }
        let minutes = Int((interval / 60).rounded())
        if minutes >= 1_440 {
            let hours = Int((interval / 3_600).rounded())
            return "\(hours / 24)d\(hours % 24)h"
        }
        if minutes >= 60 { return "\(minutes / 60)h\(minutes % 60)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "<1m"
    }

    /// 额度是从哪里查的：官方网页，或者本地的 agy 命令行
    public static func source(_ source: QuotaSnapshot.Source) -> String {
        switch source {
        case .web: "网页"
        case .agyCLI: "agy CLI"
        }
    }

    /// 查询于多久以前："刚刚"、"5 分钟前"、"16 小时前"、"3 天前"。
    public static func age(of date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date))) / 60
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        if minutes < 1_440 { return "\(minutes / 60) 小时前" }
        return "\(minutes / 1_440) 天前"
    }

    /// 额度的名字，例如 "Gemini weekly"、"Claude/GPT 5h"（和官方 agy 一样用英文的 5h / weekly）。
    public static func label(group: String, kind: QuotaWindowKind) -> String {
        // switch 表达式（Swift 5.9 起）：switch 可以直接产生一个值
        let name = switch group {
        case "Gemini Models": "Gemini"
        case "Claude and GPT models": "Claude/GPT"
        default: group   // 认不出的组名原样显示
        }
        return "\(name) \(kind == .weekly ? "weekly" : "5h")"
    }

    /// 会员等级的写法。
    public static func tier(_ tier: Tier?) -> String {
        switch tier {
        case .ultra5x: "5x"
        case .ultra20x: "20x"
        case nil: "等级未知"
        }
    }

    // MARK: - 4 条额度

    /// 看板上的一列额度：哪个组的哪种额度。
    public struct Column: Sendable, Hashable, Identifiable {
        public let group: String
        public let kind: QuotaWindowKind
        /// Identifiable：SwiftUI 的 ForEach 靠 id 区分每一列
        public var id: Self { self }
        public var label: String { QuotaDisplay.label(group: group, kind: kind) }

        /// 在快照里找到这一列的额度；还没查过、或页面上没有这一组时返回 nil。
        public func window(in snapshot: QuotaSnapshot?) -> QuotaWindow? {
            snapshot?.groups.first { $0.name == group }?.windows.first { $0.kind == kind }
        }

        /// 同组的另一条额度用完了，这一条自己没用完：这一组现在用不了，这一格变灰。
        /// 例如 5 小时额度用完时，周额度还剩 41%，要等 5 小时额度恢复才能接着用
        /// （网页上写 "the weekly limit does not currently apply"）。
        /// 由同组两条额度的状态推出来，不看说明文字，所以网页和本地 agy 两种来源一样处理。
        public func isBlocked(in snapshot: QuotaSnapshot?) -> Bool {
            guard let windows = snapshot?.groups.first(where: { $0.name == group })?.windows,
                  let own = windows.first(where: { $0.kind == kind }), own.status != .exhausted else {
                return false
            }
            return windows.contains { $0.kind != kind && $0.status == .exhausted }
        }

        /// 这一列的使用节奏：只有周额度有（见 `QuotaPace.weekly`）
        public func pace(in snapshot: QuotaSnapshot?, now: Date) -> QuotaPace? {
            window(in: snapshot).flatMap { QuotaPace.weekly($0, now: now) }
        }
    }

    // MARK: - 点开格子看详情

    /// 点一下额度格子时弹出的详情，一行一句：剩余、具体的恢复时刻、为什么变灰、节奏说明。
    /// 鼠标停留的提示要等一会儿才出来，用户想点一下就看到（2026-12-07）。
    public static func details(of window: QuotaWindow, blocked: Bool, pace: QuotaPace?, now: Date) -> [String] {
        var lines = [remaining(window, blocked: blocked, pace: pace).label]
        if let reset = window.reset {
            let time = reset.date.formatted(date: .abbreviated, time: .shortened)
            if reset.date > now {
                let about = reset.precision == .approximate ? "大约 " : ""
                lines.append("\(about)\(time) 恢复，还有 \(countdown(to: reset.date, now: now))")
            } else {
                lines.append("恢复时间（\(time)）已过，可能已经恢复，刷新后再看")
            }
        }
        if blocked {
            lines.append("同组的另一条额度用完了，要等它恢复才能接着用")
        }
        if let pace {
            lines += pace.help.split(separator: "\n").map(String.init)
        }
        return lines
    }

    // MARK: - 表头的汇总

    /// 表头上每一列下面的汇总：所有号里，这一列多剩、超支、超支较多、用完的各有几个。
    /// 二十几个号一屏看不完，表头固定在上面，不用滚动就知道整体情况。
    public struct ColumnSummary: Sendable, Equatable {
        /// 周额度比平均进度多剩的号
        public var ahead = 0
        /// 周额度超支的号（黄色），不含超支较多的
        public var over = 0
        /// 周额度超支较多的号（橙色）。和超支分开数：合成一个数时，黄色的号也被算进了橙色（用户反馈，2026-12-08）
        public var farOver = 0
        /// 用完了、还没到恢复时间的号
        public var exhausted = 0

        public init(ahead: Int = 0, over: Int = 0, farOver: Int = 0, exhausted: Int = 0) {
            self.ahead = ahead
            self.over = over
            self.farOver = farOver
            self.exhausted = exhausted
        }

        public var isEmpty: Bool { ahead == 0 && over == 0 && farOver == 0 && exhausted == 0 }
    }

    /// 汇总一列。快照为 nil 的号（还没查过）不计。
    /// 用完的号过了恢复时间就不算了：多半已经恢复，只是还没重新查。
    public static func columnSummary(of column: Column, snapshots: [QuotaSnapshot?], now: Date) -> ColumnSummary {
        var summary = ColumnSummary()
        for snapshot in snapshots {
            guard let window = column.window(in: snapshot) else { continue }
            if window.status == .exhausted {
                if window.reset.map({ $0.date > now }) ?? true { summary.exhausted += 1 }
                continue
            }
            switch column.pace(in: snapshot, now: now)?.level {
            case .ahead: summary.ahead += 1
            case .over: summary.over += 1
            case .farOver: summary.farOver += 1
            case .onTrack, nil: break
            }
        }
        return summary
    }

    /// 4 条额度，顺序和官方 agy 一致：每组先 weekly 再 5h。
    public static let columns: [Column] = [
        Column(group: "Gemini Models", kind: .weekly),
        Column(group: "Gemini Models", kind: .fiveHour),
        Column(group: "Claude and GPT models", kind: .weekly),
        Column(group: "Claude and GPT models", kind: .fiveHour),
    ]

    // MARK: - 复制

    /// 一个号的额度摘要（右键菜单"复制额度"）。例如：
    ///
    ///     alice@example.com · 20x
    ///     Gemini weekly 剩余 82%，3d3h 后恢复，多剩 2.6 天
    ///     Gemini 5h 剩余 100%
    ///     …
    ///     查询于 2026年12月1日 17:38（网页）
    public static func summary(of account: Account, snapshot: QuotaSnapshot?, now: Date) -> String {
        var lines = ["\(account.email) · \(tier(account.tier))"]
        guard let snapshot else {
            lines.append("未查询")
            return lines.joined(separator: "\n")
        }
        for column in columns {
            guard let window = column.window(in: snapshot) else {
                lines.append("\(column.label) —")
                continue
            }
            let remaining = remaining(window)
            var line = column.label + " " + remaining.label
            if let reset = window.reset {
                line += "，\(countdown(to: reset.date, now: now)) 后恢复"
            }
            if let pace = QuotaPace.weekly(window, now: now) {
                line += "，\(pace.text)"
            }
            lines.append(line)
        }
        let time = snapshot.fetchedAt.formatted(date: .abbreviated, time: .shortened)
        lines.append("查询于 \(time)（\(source(snapshot.source))）")
        return lines.joined(separator: "\n")
    }

    // MARK: - 失败原因

    /// 查询失败时，给用户看的原因和下一步。
    public static func message(for error: any Error) -> String {
        switch error {
        case WebQuotaError.chromeOpenFailed:
            return "无法打开 Chrome。"
        case WebQuotaError.tabNotFound:
            return "没找到新打开的 Chrome 窗口，请稍后重试。"
        case WebQuotaError.panelNotOpen:
            return "额度面板没有打开：请先在该账号的 Chrome 里手动打开一次网页版 agy，完成首次设置。"
        case WebQuotaError.accountMismatch:
            return "页面上的账号不是这个邮箱：Chrome 里可能没有这个账号的 profile。"
        case WebQuotaError.page(.noQuotaInformation):
            return "页面显示没有额度信息。"
        case WebQuotaError.page(.otherSettingsScreen):
            return "设置面板打开了，但不是额度页：网页可能改版了。"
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
        case LoginError.agyNotFound:
            return "没有找到 agy 命令行。请把它安装在 ~/.local/bin、/opt/homebrew/bin 或 /usr/local/bin。"
        case LoginError.noLoginURL:
            return "agy 没有给出登录链接，请重试。"
        case LoginError.failed(let reason):
            return "登录失败：\(reason)\n原来的登录保持不变，可以重试。"
        case LoginError.logoutFailed(let reason):
            return "退出登录失败：\(reason)"
        case LoginError.cancelled:
            return "这次登录已经取消。"
        case AgyStatusError.notLoggedIn:
            return "agy 没有登录。"
        case AgyStatusError.timedOut:
            return "agy 没有及时给出状态，请稍后重试。"
        case AgyStatusError.exited:
            return "agy 意外退出了，请稍后重试。"
        case AgyStatusError.failed(let reason):
            return "agy 报错：\(reason)"
        case AgyStatusError.authenticationStalled:
            return "agy 是登录着的，但这次没能及时完成登录验证，可能是网络或代理不稳，请稍后重试。"
        case AgyStatusError.unrecognized:
            return "认不出 agy 给出的额度，agy 可能更新了格式。"
        default:
            return "查询失败：\(error.localizedDescription)"
        }
    }
}
