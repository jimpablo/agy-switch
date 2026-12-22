import Foundation

// 额度页解析器：把网页内容区的元素列表变成结构化的额度数据。
// 纯函数，不碰浏览器，所以可以完全用 Fixtures 里的样例来测试。
//
// 原则：只认识实测见过的英文写法。遇到认不出的内容就报错，绝不猜测——
// 猜错的额度比没有额度更糟，因为用户会据此决定用哪个号。

/// 网页内容区（AXWebArea）里的一个元素：无障碍角色 + 显示的文字。
public struct PageElement: Codable, Sendable, Equatable {
    public let role: String
    public let text: String

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

/// 从额度页解析出来的内容。账号邮箱由调用方和预期的邮箱核对。
public struct QuotaPage: Sendable, Equatable {
    /// 页面上显示的账号邮箱；找不到时为 nil。
    public let accountEmail: String?
    /// 套餐名，例如 "Google AI Ultra"。
    public let plan: String?
    /// 由套餐说明文字识别出的等级；认不出时为 nil。
    public let detectedTier: Tier?
    public let groups: [QuotaGroup]
}

/// 页面不是预期的样子。宁可明确报错，也不猜测。
public enum QuotaPageError: Error, Equatable, Sendable {
    /// 找不到额度面板（"Usage"）：设置面板没有打开。
    case settingsPanelNotOpen
    /// 设置面板打开了，显示的却是别的设置页：网址或页面改版了。
    /// 2026-12-21 改版后，旧地址 `settingsScreen=Models` 打开的就是模型设置页。
    case otherSettingsScreen
    /// 面板打开了，但页面显示 "No quota information available."。
    case noQuotaInformation
    /// 面板打开了，但认不出额度行：页面可能改版了，或者不是英文。
    case unrecognizedLayout
}

public enum QuotaPageParser {
    /// 额度面板的标题：
    /// - "Usage"：2026-12-21 改版后，额度单独成了设置里的一页（`settingsScreen=Usage`）；
    /// - "Models & Usage"：改版前，模型和额度在同一页。保留它，以防新版是分批上线的。
    static let panelTitles = ["Usage", "Models & Usage"]

    /// 面板标题里还包着刷新按钮，所以读到的标题是 "Usage Refresh quota and credits data"。
    static let refreshButtonText = "Refresh quota and credits data"

    /// 两个模型分组的标题，按页面上的顺序。
    static let groupNames = ["Gemini Models", "Claude and GPT models"]

    /// 每个分组里的两行额度，按页面上的顺序。
    static let rows: [(label: String, kind: QuotaWindowKind)] = [
        ("Weekly Limit Remaining", .weekly),
        ("Five Hour Limit Remaining", .fiveHour),
    ]

    /// 解析额度页。`fetchedAt` 用来把 "fully refresh in 2 days, 1 hour" 推算成具体时间。
    public static func parse(_ elements: [PageElement], fetchedAt: Date) throws -> QuotaPage {
        // 1. 以额度面板的标题为锚点。内容区有时还带着背景内容（侧边栏、输入框），
        //    所以不能按固定位置取，只能先找到这个标题。
        guard let anchor = elements.firstIndex(where: isPanelHeading) else {
            // 账号按钮只在设置面板的侧栏里：有它，说明设置打开了，只是不在额度页。
            // 加载中不会误报：实测读到侧栏时，额度页的标题已经在了，只是额度数据还没到。
            if elements.contains(where: { accountEmail(onButton: $0) != nil }) {
                throw QuotaPageError.otherSettingsScreen
            }
            throw QuotaPageError.settingsPanelNotOpen
        }
        // 标题之后才是额度面板的内容。转成 Array，下标从 0 重新开始，后面好处理。
        let panel = Array(elements[(anchor + 1)...])

        if panel.contains(where: { $0.text.hasPrefix("No quota information") }) {
            throw QuotaPageError.noQuotaInformation
        }

        // 2. 依次解析各部分。任何一个分组认不出，整页都报错。
        let (plan, tier) = planAndTier(in: panel)
        let groups = try groupNames.map { try group(named: $0, in: panel, fetchedAt: fetchedAt) }

        return QuotaPage(
            accountEmail: accountEmail(in: elements, before: anchor),
            plan: plan,
            detectedTier: tier,
            groups: groups
        )
    }

    /// 是不是额度面板的标题：去掉刷新按钮的文字后，必须和已知的标题完全一样。
    /// 不用前缀判断：改版后设置里还有 "Models" 页，以后也可能有别的 "Usage …" 标题。
    static func isPanelHeading(_ element: PageElement) -> Bool {
        guard element.role == "AXHeading" else { return false }
        var title = element.text
        if title.hasSuffix(" " + refreshButtonText) {
            title.removeLast(refreshButtonText.count + 1)
        }
        return panelTitles.contains(title)
    }

    // MARK: - 账号和套餐

    /// 账号按钮在额度面板标题的前面，文字形如 "Alice Example Alice Example alice@example.com"。
    /// 只在设置面板里找：从锚点往前，遇到上一个标题（改版后是侧栏的 "SYSTEM"，之前是 "Settings"）就停，
    /// 这样不会误取背景内容（例如对话标题）里出现的邮箱。
    private static func accountEmail(in elements: [PageElement], before anchor: Int) -> String? {
        for element in elements[..<anchor].reversed() {
            if element.role == "AXHeading" { break }
            if let email = accountEmail(onButton: element) { return email }
        }
        return nil
    }

    /// 账号按钮上的邮箱：按钮文字的最后一个词像邮箱时返回它。
    private static func accountEmail(onButton element: PageElement) -> String? {
        guard element.role == "AXButton",
              let lastWord = element.text.split(separator: " ").last,
              looksLikeEmail(lastWord) else {
            return nil
        }
        return String(lastWord)
    }

    private static func looksLikeEmail(_ text: Substring) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
    }

    /// "Your plan:" 后面依次是套餐名和套餐说明。等级由套餐说明判断（实测所有号全部正确）：
    /// - 20x："You are subscribed to the best Google AI plan."
    /// - 5x： "You can upgrade to a higher Google AI Ultra plan to receive the highest rate limits."
    ///
    /// 套餐名有两种读法，都要认：
    /// - 单独一个元素：`Your plan:` → `Google AI Ultra` → 说明（2026-11-30 的样例）；
    /// - 和标签在同一个元素里：`Your plan: Google AI Ultra` → 说明（2026-12-06 实际读到的）。
    /// 前缀带冒号，不会误认横幅里的 "Your plan's baseline quota will refresh …"。
    private static func planAndTier(in panel: [PageElement]) -> (plan: String?, tier: Tier?) {
        let prefix = "Your plan:"
        guard let label = panel.firstIndex(where: { $0.text.hasPrefix(prefix) }) else {
            return (nil, nil)
        }
        let inline = panel[label].text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        // 同一个元素里有套餐名时，说明紧跟在后面；否则套餐名和说明依次在后面两个元素里
        let planIndex = inline.isEmpty ? label + 1 : label
        guard planIndex < panel.count else { return (nil, nil) }
        let plan = inline.isEmpty ? panel[planIndex].text : inline
        let description = planIndex + 1 < panel.count ? panel[planIndex + 1].text : ""

        guard plan == "Google AI Ultra" else { return (plan, nil) }
        if description.hasPrefix("You are subscribed to the best Google AI plan") {
            return (plan, .ultra20x)
        }
        if description.hasPrefix("You can upgrade to a higher Google AI Ultra plan") {
            return (plan, .ultra5x)
        }
        return (plan, nil)
    }

    // MARK: - 额度分组

    /// 一个分组的结构：标题，然后是周额度和 5 小时额度两行。
    /// 每一行：行标题 → 说明文字（可选）→ 百分比（可选）。
    private static func group(named name: String, in panel: [PageElement], fetchedAt: Date) throws -> QuotaGroup {
        guard let heading = panel.firstIndex(where: { $0.role == "AXHeading" && $0.text == name }) else {
            throw QuotaPageError.unrecognizedLayout
        }

        var index = heading + 1   // 当前读到的位置
        var windows: [QuotaWindow] = []

        for row in rows {
            // 行标题必须紧跟在后面，而且顺序固定
            guard index < panel.count, panel[index].text == row.label else {
                throw QuotaPageError.unrecognizedLayout
            }
            index += 1

            // 说明文字：下一个普通文字，既不是百分比，也不是下一行的行标题
            var detail: String?
            if index < panel.count,
               panel[index].role == "AXStaticText",
               percentage(from: panel[index].text) == nil,
               !rows.contains(where: { $0.label == panel[index].text }) {
                detail = panel[index].text
                index += 1
            }

            // 百分比
            var fraction: Double?
            if index < panel.count, let value = percentage(from: panel[index].text) {
                fraction = value
                index += 1
            }

            windows.append(try window(kind: row.kind, fraction: fraction, detail: detail, fetchedAt: fetchedAt))
        }
        return QuotaGroup(name: name, windows: windows)
    }

    /// 说明文字的开头 → 状态，以及句子里的时间是不是这一条额度自己的恢复时间。
    /// 只认实测见过的整句开头，而且必须和所在的行对得上。
    ///
    /// 两句 "does not currently apply" 也以 "You have hit your" 开头，说的却是同组另一条额度用完了。
    /// 以前只看 "You have hit your" 就当成用完，结果 5 小时额度用完时，
    /// 还剩 41% 的周额度被显示成"已用完"，倒计时也成了 5 小时额度的（2026-12-07 实测）。
    static let details: [(kind: QuotaWindowKind, prefix: String, status: QuotaWindow.Status, ownReset: Bool)] = [
        (.weekly, "You have used some of your weekly limit, it will fully refresh in", .available, true),
        (.weekly, "You have hit your weekly limit, it refreshes in", .exhausted, true),
        // 5 小时额度用完了：周额度自己没用完，网页照常显示它的百分比，所以是普通的剩余。
        // "现在用不了"由同组的 5 小时额度体现（看板上把这一格变灰，见 QuotaDisplay.Column.isBlocked）。
        // 句子里是 5 小时额度的恢复时间，所以这里不给周额度恢复时间；
        // 记录快照时会沿用上次查到的（QuotaSnapshot.carryingResets）
        (.weekly, "You have hit your 5-hour limit, so the weekly limit does not currently apply.", .available, false),
        (.fiveHour, "You have used some of your 5-hour limit, it will fully refresh in", .available, true),
        (.fiveHour, "You have hit your 5-hour limit, it will refresh in", .exhausted, true),
        // 周额度用完了：5 小时额度这一行没有百分比，只能写"暂不适用"；句子里是周额度的恢复时间
        (.fiveHour, "You have hit your weekly limit, the 5-hour limit does not currently apply.", .notApplicable, false),
    ]

    /// 根据说明文字判断状态、推算恢复时间。只认识实测见过的写法。
    private static func window(kind: QuotaWindowKind, fraction: Double?, detail: String?,
                               fetchedAt: Date) throws -> QuotaWindow {
        // 没有说明文字：满额、还没用过。这时必须有百分比。
        guard let detail else {
            guard let fraction else { throw QuotaPageError.unrecognizedLayout }
            return QuotaWindow(kind: kind, remainingFraction: fraction, status: .available,
                               detail: nil, reset: nil)
        }

        guard let known = details.first(where: { $0.kind == kind && detail.hasPrefix($0.prefix) }) else {
            throw QuotaPageError.unrecognizedLayout
        }

        guard known.ownReset else {
            // 句子里的时间说的是另一条额度什么时候恢复，不是这一条的，所以不推算恢复时间。
            return QuotaWindow(kind: kind, remainingFraction: fraction, status: known.status,
                               detail: detail, reset: nil)
        }

        // 句子里的时间是这一条的恢复时间：必须能取出来，否则说明写法变了
        guard let text = refreshText(in: detail), let seconds = duration(from: text) else {
            throw QuotaPageError.unrecognizedLayout
        }
        let reset = ResetTime(date: fetchedAt.addingTimeInterval(seconds), precision: .approximate)
        return QuotaWindow(kind: kind, remainingFraction: fraction, status: known.status,
                           detail: detail, reset: reset)
    }

    // MARK: - 文字小工具

    /// "8%" → 0.08；不是百分比时返回 nil。
    static func percentage(from text: String) -> Double? {
        // wholeMatch：整段文字必须完全符合，"8% left" 这种不算
        guard let match = text.wholeMatch(of: /(\d{1,3})%/),
              let value = Int(match.1), value <= 100 else {
            return nil
        }
        return Double(value) / 100
    }

    /// 取出说明文字里的相对时间：
    /// "…it will fully refresh in 2 days, 1 hour." → "2 days, 1 hour"
    /// "…it refreshes in 1 day, 1 hour. If on a supported…" → "1 day, 1 hour"
    static func refreshText(in detail: String) -> String? {
        // ([^.]+)：一直取到下一个句号为止
        guard let match = detail.firstMatch(of: /refresh(?:es)? in ([^.]+)\./) else { return nil }
        return String(match.1)
    }

    /// 把 "2 days, 14 hours" 这样的相对时间换算成秒数；认不出时返回 nil。
    static func duration(from text: String) -> TimeInterval? {
        let parts = text.split(separator: ", ")
        guard !parts.isEmpty else { return nil }

        var seconds = 0
        for part in parts {
            // 每一段是 "数字 单位"，单位可以是单数或复数（s?）
            guard let match = part.wholeMatch(of: /(\d+) (day|hour|minute)s?/),
                  let value = Int(match.1) else {
                return nil
            }
            switch match.2 {
            case "day": seconds += value * 86_400
            case "hour": seconds += value * 3_600
            default: seconds += value * 60
            }
        }
        return TimeInterval(seconds)
    }
}
