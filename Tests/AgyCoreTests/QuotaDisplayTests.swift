import Foundation
import Testing
@testable import AgyCore

// 看板显示格式的测试（DESIGN §1 "看板界面"）。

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
    (.available, 1.0, true, ">99%", .normal),         // 用过一点，四舍五入成了 100%
    (.available, 0.0, true, "<1%", .low),             // 说明文字说没用完，只是四舍五入成了 0%
    (.available, 0.004, true, "<1%", .low),           // 本地 agy 的精确小数
    (.available, 0.996, true, ">99%", .normal),
    (.available, 0.15, true, "15%", .low),            // 不到 20%：橙色
    (.available, 0.2, true, "20%", .normal),
    (.exhausted, 0.0, true, "已用完", .exhausted),
    (.notApplicable, nil, false, "暂不适用", .notApplicable),
]

@Test(arguments: remainingCases)
func showsRemaining(status: QuotaWindow.Status, fraction: Double?, usedSome: Bool,
                    text: String, style: QuotaDisplay.Style) {
    let remaining = QuotaDisplay.remaining(window(status, fraction, usedSome: usedSome))
    #expect(remaining.text == text)
    #expect(remaining.style == style)
}

/// 进度条：用完是空的；暂不适用不画。
@Test func barLength() {
    #expect(QuotaDisplay.remaining(window(.available, 0.56, usedSome: true)).bar == 0.56)
    #expect(QuotaDisplay.remaining(window(.exhausted, 0.0, usedSome: true)).bar == 0)
    #expect(QuotaDisplay.remaining(window(.notApplicable, nil, usedSome: false)).bar == nil)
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
    #expect(QuotaDisplay.label(group: "Gemini Models", kind: .weekly) == "Gemini 周")
    #expect(QuotaDisplay.label(group: "Claude and GPT models", kind: .fiveHour) == "Claude/GPT 5 小时")
    #expect(QuotaDisplay.label(group: "New Models", kind: .weekly) == "New Models 周")   // 认不出的组名原样显示
}

// MARK: - 排序

private func snapshot(_ email: String, claudeWeekly: QuotaWindow) -> QuotaSnapshot {
    QuotaSnapshot(email: email, fetchedAt: now, source: .web, plan: nil, groups: [
        QuotaGroup(name: "Claude and GPT models", windows: [claudeWeekly]),
    ])
}

/// 当前登录的号永远在最前；其余按 Claude 周剩余从多到少；用完的靠后；没查过的最后；一样多时保持添加顺序。
@Test func sortsByClaudeWeeklyWithCurrentFirst() {
    let accounts = ["a", "b", "c", "d", "e", "f"].map { Account(email: "\($0)@example.com") }
    let snapshots = SnapshotList([
        snapshot("a@example.com", claudeWeekly: window(.available, 0.3, usedSome: true)),
        snapshot("b@example.com", claudeWeekly: window(.exhausted, 0.0, usedSome: true)),
        snapshot("c@example.com", claudeWeekly: window(.available, 0.9, usedSome: true)),
        snapshot("e@example.com", claudeWeekly: window(.available, 0.3, usedSome: true)),
        snapshot("f@example.com", claudeWeekly: window(.available, 0.1, usedSome: true)),
    ])

    let sorted = QuotaDisplay.sorted(accounts, snapshots: snapshots, by: .claudeWeekly, current: "f@example.com")

    #expect(sorted.map(\.email) == ["f", "c", "a", "e", "b", "d"].map { "\($0)@example.com" })
}

@Test func addedOrderKeepsCurrentFirst() {
    let accounts = ["a", "b", "c"].map { Account(email: "\($0)@example.com") }
    let sorted = QuotaDisplay.sorted(accounts, snapshots: SnapshotList(), by: .added, current: "c@example.com")
    #expect(sorted.map(\.email) == ["c@example.com", "a@example.com", "b@example.com"])
}

// MARK: - 失败原因

@Test func explainsFailuresWithNextStep() {
    #expect(QuotaDisplay.message(for: WebQuotaError.panelNotOpen).contains("手动打开一次网页版"))
    #expect(QuotaDisplay.message(for: WebQuotaError.accountMismatch).contains("profile"))
    #expect(QuotaDisplay.message(for: CuaDriverError.commandFailed(exitCode: 1, message: "daemon not running"))
        .contains("CuaDriver.app"))
}
