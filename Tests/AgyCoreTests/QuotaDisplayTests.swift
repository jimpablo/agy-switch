import Foundation
import Testing
@testable import AgyCore

// 看板显示格式的测试（DESIGN §7）。

private let now = Date(timeIntervalSince1970: 1_796_000_000)

private func window(_ status: QuotaWindow.Status, _ fraction: Double?, usedSome: Bool) -> QuotaWindow {
    QuotaWindow(kind: .weekly, remainingFraction: fraction, status: status, detail: nil,
                reset: usedSome ? ResetTime(date: now.addingTimeInterval(3_600), precision: .approximate) : nil)
}

// MARK: - 剩余额度

/// (状态, 剩余比例, 是否用过（有恢复时间）, 显示文字, 样式)
private let remainingCases: [(QuotaWindow.Status, Double?, Bool, String, QuotaDisplay.Style)] = [
    (.available, 0.56, true, "56%", .normal),
    (.available, 1.0, false, "100%", .normal),        // 满额，还没用过
    (.available, 1.0, true, "100%", .normal),         // 用过一点，网页也显示 100%：和网页一致
    (.available, 0.0, true, "0%", .low),              // 说明文字说没用完，网页显示 0%：和网页一致
    (.available, 0.004, true, "0%", .low),            // 本地 agy 的精确小数，同样四舍五入
    (.available, 0.996, true, "100%", .normal),
    (.available, 0.15, true, "15%", .low),            // 不到 20%：橙色
    (.available, 0.2, true, "20%", .normal),
    (.exhausted, 0.0, true, "已用完", .exhausted),
    (.notApplicable, nil, false, "暂不适用", .dimmed),         // 周额度用完时的 5 小时额度：页面上没有数字
    (.notApplicable, 0.41, false, "41%", .dimmed),            // 0.2.5 存的周额度、或 agy 的 disabled 带数字：照常显示，变灰
]

@Test(arguments: remainingCases)
func showsRemaining(status: QuotaWindow.Status, fraction: Double?, usedSome: Bool,
                    text: String, style: QuotaDisplay.Style) {
    let remaining = QuotaDisplay.remaining(window(status, fraction, usedSome: usedSome))
    #expect(remaining.text == text)
    #expect(remaining.style == style)
}

/// 进度条：用完是空的；暂不适用没有数字时不画，有数字时照画。
@Test func barLength() {
    #expect(QuotaDisplay.remaining(window(.available, 0.56, usedSome: true)).bar == 0.56)
    #expect(QuotaDisplay.remaining(window(.exhausted, 0.0, usedSome: true)).bar == 0)
    #expect(QuotaDisplay.remaining(window(.notApplicable, nil, usedSome: false)).bar == nil)
    #expect(QuotaDisplay.remaining(window(.notApplicable, 0.41, usedSome: false)).bar == 0.41)
}

/// 界面上的写法：百分比前面加"剩余"，其他原样。
@Test func remainingLabel() {
    #expect(QuotaDisplay.remaining(window(.available, 0.56, usedSome: true)).label == "剩余 56%")
    #expect(QuotaDisplay.remaining(window(.exhausted, 0.0, usedSome: true)).label == "已用完")
    #expect(QuotaDisplay.remaining(window(.notApplicable, nil, usedSome: false)).label == "暂不适用")
    #expect(QuotaDisplay.remaining(window(.available, nil, usedSome: false)).label == "—")
}

/// 同组另一条额度用完了：数字和进度条照常（和网页一样），只是变灰；快用完的橙色也让位给灰色。
@Test func blockedWindowKeepsItsNumberButIsDimmed() {
    let blocked = QuotaDisplay.remaining(window(.available, 0.41, usedSome: false), blocked: true)
    #expect(blocked == QuotaDisplay.Remaining(text: "41%", style: .dimmed, bar: 0.41, isPercent: true))
    #expect(blocked.label == "剩余 41%")
    #expect(QuotaDisplay.remaining(window(.available, 0.15, usedSome: true), blocked: true).style == .dimmed)
    // 自己用完了就是"已用完"，不受影响
    #expect(QuotaDisplay.remaining(window(.exhausted, 0.0, usedSome: true), blocked: true).style == .exhausted)
}

// MARK: - 同组用完时变灰

private func group(_ name: String, weekly: QuotaWindow.Status, _ weeklyFraction: Double?,
                   fiveHour: QuotaWindow.Status, _ fiveHourFraction: Double?) -> QuotaGroup {
    QuotaGroup(name: name, windows: [
        QuotaWindow(kind: .weekly, remainingFraction: weeklyFraction, status: weekly, detail: nil, reset: nil),
        QuotaWindow(kind: .fiveHour, remainingFraction: fiveHourFraction, status: fiveHour, detail: nil, reset: nil),
    ])
}

/// (周额度状态, 5 小时额度状态, 周额度那一格变灰, 5 小时那一格变灰)
private let blockedCases: [(QuotaWindow.Status, QuotaWindow.Status, Bool, Bool)] = [
    (.available, .available, false, false),
    (.available, .exhausted, true, false),       // 5 小时额度用完：周额度还剩多少照常显示，变灰
    (.exhausted, .notApplicable, false, true),   // 周额度用完：5 小时额度"暂不适用"
    (.exhausted, .available, false, true),       // 本地 agy 来源没有"暂不适用"，同样变灰
    (.exhausted, .exhausted, false, false),      // 两条都用完：都是红色
]

@Test(arguments: blockedCases)
func blockedByTheOtherWindowOfTheGroup(weekly: QuotaWindow.Status, fiveHour: QuotaWindow.Status,
                                       weeklyBlocked: Bool, fiveHourBlocked: Bool) {
    let snapshot = QuotaSnapshot(email: "alice@example.com", fetchedAt: now, source: .web, plan: nil, groups: [
        group("Gemini Models", weekly: weekly, 0.41, fiveHour: fiveHour, 0.5),
        group("Claude and GPT models", weekly: .available, 0.8, fiveHour: .available, 1),
    ])
    #expect(QuotaDisplay.columns[0].isBlocked(in: snapshot) == weeklyBlocked)
    #expect(QuotaDisplay.columns[1].isBlocked(in: snapshot) == fiveHourBlocked)
    // 只看同一组：另一组不受影响
    #expect(QuotaDisplay.columns[2].isBlocked(in: snapshot) == false)
    #expect(QuotaDisplay.columns[3].isBlocked(in: snapshot) == false)
}

@Test func notBlockedWithoutSnapshot() {
    #expect(QuotaDisplay.columns[0].isBlocked(in: nil) == false)
}

// MARK: - 时间

private let countdownCases: [(TimeInterval, String)] = [
    (2 * 86_400 + 7 * 3_600 + 59 * 60, "2d7h"),   // 不足一小时的部分舍去
    (86_400, "1d0h"),
    (4 * 3_600 + 23 * 60 + 30, "4h23m"),
    (23 * 60, "23m"),
    (30, "<1m"),
    (0, "可能已恢复"),
    (-600, "可能已恢复"),                            // 已经过了恢复时间
]

@Test(arguments: countdownCases)
func showsCountdown(secondsLeft: TimeInterval, text: String) {
    #expect(QuotaDisplay.countdown(to: now.addingTimeInterval(secondsLeft), now: now) == text)
}

private let ageCases: [(TimeInterval, String)] = [
    (30, "刚刚"),
    (5 * 60, "5 分钟前"),
    (16 * 3_600 + 59 * 60, "16 小时前"),
    (3 * 86_400, "3 天前"),
]

@Test(arguments: ageCases)
func showsQueryAge(secondsAgo: TimeInterval, text: String) {
    #expect(QuotaDisplay.age(of: now.addingTimeInterval(-secondsAgo), now: now) == text)
}

// MARK: - 标签

@Test func labelsWindows() {
    #expect(QuotaDisplay.label(group: "Gemini Models", kind: .weekly) == "Gemini weekly")
    #expect(QuotaDisplay.label(group: "Claude and GPT models", kind: .fiveHour) == "Claude/GPT 5h")
    #expect(QuotaDisplay.label(group: "New Models", kind: .weekly) == "New Models weekly")   // 认不出的组名原样显示
}

@Test func showsTier() {
    #expect(QuotaDisplay.tier(.ultra5x) == "5x")
    #expect(QuotaDisplay.tier(.ultra20x) == "20x")
    #expect(QuotaDisplay.tier(nil) == "等级未知")
}

// MARK: - 4 条额度

/// 顺序和官方 agy 一致：每组先 weekly 再 5h。
@Test func columnsFollowOfficialOrder() {
    #expect(QuotaDisplay.columns.map(\.label) == ["Gemini weekly", "Gemini 5h", "Claude/GPT weekly", "Claude/GPT 5h"])
}

@Test func columnFindsItsWindow() {
    let weekly = window(.available, 0.56, usedSome: true)
    let fiveHour = QuotaWindow(kind: .fiveHour, remainingFraction: 0.9, status: .available, detail: nil, reset: nil)
    let claudeOnly = QuotaSnapshot(email: "alice@example.com", fetchedAt: now, source: .web, plan: nil, groups: [
        QuotaGroup(name: "Claude and GPT models", windows: [weekly, fiveHour]),
    ])

    #expect(QuotaDisplay.columns[2].window(in: claudeOnly) == weekly)
    #expect(QuotaDisplay.columns[3].window(in: claudeOnly) == fiveHour)
    #expect(QuotaDisplay.columns[0].window(in: claudeOnly) == nil)   // 页面上没有这一组
    #expect(QuotaDisplay.columns[0].window(in: nil) == nil)          // 还没查过
}

// MARK: - 失败原因

@Test func explainsFailuresWithNextStep() {
    #expect(QuotaDisplay.message(for: WebQuotaError.panelNotOpen).contains("手动打开一次网页版"))
    #expect(QuotaDisplay.message(for: WebQuotaError.accountMismatch).contains("profile"))
    #expect(QuotaDisplay.message(for: CuaDriverError.commandFailed(exitCode: 1, message: "daemon not running"))
        .contains("CuaDriver.app"))
}

@Test func namesQuotaSource() {
    #expect(QuotaDisplay.source(.web) == "网页")
    #expect(QuotaDisplay.source(.agyCLI) == "agy CLI")
    #expect(QuotaDisplay.message(for: AgyStatusError.notLoggedIn) == "agy 没有登录。")
}

// MARK: - 复制

/// 右键"复制额度"：一个号一段文字，4 条额度按看板的顺序。
@Test func summarizesAnAccount() {
    let weekly = QuotaWindow(kind: .weekly, remainingFraction: 0.82, status: .available, detail: nil,
                             reset: ResetTime(date: now.addingTimeInterval(3 * 86_400 + 3 * 3_600 + 60), precision: .approximate))
    let fiveHour = QuotaWindow(kind: .fiveHour, remainingFraction: 1, status: .available, detail: nil, reset: nil)
    let exhausted = QuotaWindow(kind: .weekly, remainingFraction: 0, status: .exhausted, detail: nil,
                                reset: ResetTime(date: now.addingTimeInterval(2 * 3_600 + 11 * 60 + 30), precision: .exact))
    let notApplicable = QuotaWindow(kind: .fiveHour, remainingFraction: nil, status: .notApplicable, detail: nil, reset: nil)
    let snapshot = QuotaSnapshot(email: "alice@example.com", fetchedAt: now, source: .web, plan: "Google AI Ultra",
                                 groups: [QuotaGroup(name: "Gemini Models", windows: [weekly, fiveHour]),
                                          QuotaGroup(name: "Claude and GPT models", windows: [exhausted, notApplicable])])
    let account = Account(email: "alice@example.com", tier: .ultra20x)

    let lines = QuotaDisplay.summary(of: account, snapshot: snapshot, now: now).split(separator: "\n")

    #expect(lines[0] == "alice@example.com · 20x")
    #expect(lines[1] == "Gemini weekly 剩余 82%，3d3h 后恢复")
    #expect(lines[2] == "Gemini 5h 剩余 100%")
    #expect(lines[3] == "Claude/GPT weekly 已用完，2h11m 后恢复")
    #expect(lines[4] == "Claude/GPT 5h 暂不适用")
    #expect(lines[5].hasPrefix("查询于 ") && lines[5].hasSuffix("（网页）"))
}

/// 5 小时额度用完：周额度照样写出剩余，和网页一样；下一行就是 5 小时额度用完（2026-12-07 的实际情况）。
@Test func summarizesWeeklyBlockedByFiveHour() {
    let weekly = QuotaWindow(kind: .weekly, remainingFraction: 0.41, status: .available, detail: nil, reset: nil)
    let fiveHour = QuotaWindow(kind: .fiveHour, remainingFraction: 0, status: .exhausted, detail: nil,
                               reset: ResetTime(date: now.addingTimeInterval(2 * 3_600 + 9 * 60 + 30), precision: .approximate))
    let snapshot = QuotaSnapshot(email: "alice@example.com", fetchedAt: now, source: .web, plan: "Google AI Ultra",
                                 groups: [QuotaGroup(name: "Gemini Models", windows: [weekly, fiveHour])])

    let lines = QuotaDisplay.summary(of: Account(email: "alice@example.com"), snapshot: snapshot, now: now)
        .split(separator: "\n")

    #expect(lines[1] == "Gemini weekly 剩余 41%")
    #expect(lines[2] == "Gemini 5h 已用完，2h9m 后恢复")
}

@Test func summarizesAnAccountNeverQueried() {
    let text = QuotaDisplay.summary(of: Account(email: "bob@example.com"), snapshot: nil, now: now)
    #expect(text == "bob@example.com · 等级未知\n未查询")
}
