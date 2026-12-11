import Foundation
import Testing
@testable import AgyCore

// 周额度使用节奏的测试（DESIGN §7.2）。

private let now = Date(timeIntervalSince1970: 1_796_000_000)
private let day: TimeInterval = 86_400

private func weekly(_ fraction: Double?, status: QuotaWindow.Status = .available,
                    resetIn: TimeInterval?) -> QuotaWindow {
    QuotaWindow(kind: .weekly, remainingFraction: fraction, status: status, detail: nil,
                reset: resetIn.map { ResetTime(date: now.addingTimeInterval($0), precision: .exact) })
}

/// 竖线的位置 = 离恢复还剩几天 / 7。差几天的量 = (实际剩余 - 应该剩余) × 7。
@Test func comparesRemainingWithAnEvenWeek() throws {
    // 还有 3.5 天恢复：平均用的话应该还剩一半；实际剩 30%，多用了 1.4 天的量
    let pace = try #require(QuotaPace.weekly(weekly(0.3, resetIn: 3.5 * day), now: now))
    #expect(pace.expected == 0.5)
    #expect(abs(pace.days - -1.4) < 1e-9)
    #expect(abs(pace.dailyBudget - 0.3 / 3.5) < 1e-9)
    #expect(abs(pace.rate - 0.6) < 1e-9)
    #expect(pace.text == "超支 1.4 天")
}

/// (剩余, 离恢复几天, 节奏, 文字)
private let levelCases: [(Double, Double, QuotaPace.Level, String)] = [
    (0.82, 3.2, .ahead, "多剩 2.5 天"),       // 应剩 46%，实际 82%
    (0.30, 1.0, .ahead, "多剩 1.1 天"),       // 只剩 30%，但明天就恢复：够用
    (0.15, 0.5, .ahead, "多剩 0.6 天"),       // 还剩 15%（以前是橙色），按平均速度绰绰有余
    (0.50, 3.5, .onTrack, "节奏正常"),
    (0.57, 3.5, .onTrack, "节奏正常"),        // 多剩 0.49 天：还不到半天
    (0.43, 3.5, .onTrack, "节奏正常"),        // 超支 0.49 天
    (0.90, 6.9, .over, "超支 0.6 天"),        // 刚开始一小时就用了 10%
    (0.55, 5.0, .over, "超支 1.1 天"),        // 每天还能用平均速度的 77%：黄色
    (0.60, 6.5, .farOver, "超支 2.3 天"),     // 才过半天就用了 40%：超支一天半以上
    (0.004, 1.1, .farOver, "超支 1.1 天"),    // 只差 1.1 天的量，但剩余见底，每天只能用平均速度的 3%
]

@Test(arguments: levelCases)
func classifiesPace(remaining: Double, daysLeft: Double, level: QuotaPace.Level, text: String) throws {
    let pace = try #require(QuotaPace.weekly(weekly(remaining, resetIn: daysLeft * day), now: now))
    #expect(pace.level == level)
    #expect(pace.text == text)
}

/// 每天能用的不到平均速度一半，就算超支只差一点点也是"较多"：快到恢复时差一点就见底了。
@Test func lowRateMeansFarOver() throws {
    // 还有 1 天：应剩 14.3%，实际 7%，超支 0.51 天，每天只能用平均速度的 49%
    let pace = try #require(QuotaPace.weekly(weekly(0.07, resetIn: day), now: now))
    #expect(pace.days <= -0.5)
    #expect(pace.rate < 0.5)
    #expect(pace.level == .farOver)
}

/// 算不出节奏的情况：满额还没开始、用完了、恢复时间已过、5 小时额度、没有数字。
@Test func noPaceWithoutARunningWeek() {
    #expect(QuotaPace.weekly(weekly(1, resetIn: nil), now: now) == nil)
    #expect(QuotaPace.weekly(weekly(0, status: .exhausted, resetIn: 2 * day), now: now) == nil)
    #expect(QuotaPace.weekly(weekly(0.4, resetIn: -60), now: now) == nil)
    #expect(QuotaPace.weekly(weekly(0.4, resetIn: 0), now: now) == nil)
    #expect(QuotaPace.weekly(weekly(nil, status: .notApplicable, resetIn: 2 * day), now: now) == nil)
    let fiveHour = QuotaWindow(kind: .fiveHour, remainingFraction: 0.5, status: .available, detail: nil,
                               reset: ResetTime(date: now.addingTimeInterval(3_600), precision: .exact))
    #expect(QuotaPace.weekly(fiveHour, now: now) == nil)
}

/// 网页按"6 days, 23 hours"推算的恢复时间可能比 7 天多一点：竖线不超过满格。
@Test func expectedNeverExceedsFull() throws {
    let pace = try #require(QuotaPace.weekly(weekly(0.99, resetIn: 7 * day + 600), now: now))
    #expect(pace.expected == 1)
    #expect(pace.level == .onTrack)
}

/// 时间在走，剩余不变：竖线往左走，同一个快照会从超支慢慢变成正常、多剩。
@Test func paceFollowsTheClock() throws {
    let window = weekly(0.5, resetIn: 5 * day)
    let today = try #require(QuotaPace.weekly(window, now: now))
    let dayAndHalfLater = try #require(QuotaPace.weekly(window, now: now.addingTimeInterval(1.5 * day)))
    let fourDaysLater = try #require(QuotaPace.weekly(window, now: now.addingTimeInterval(4 * day)))
    #expect(today.level == .farOver)        // 应剩 71%
    #expect(dayAndHalfLater.level == .onTrack) // 应剩 50%
    #expect(fourDaysLater.level == .ahead)  // 应剩 14%
}

@Test func helpExplainsTheNumbers() throws {
    let pace = try #require(QuotaPace.weekly(weekly(0.3, resetIn: 3.5 * day), now: now))
    #expect(pace.help.contains("应剩 50%，实际剩 30%"))
    #expect(pace.help.contains("多用了约 1.4 天的量"))
    #expect(pace.help.contains("剩余平摊到恢复前是每天 9%"))
}

/// 多剩时只陈述数字，不劝人多用：截图会发给家庭组成员看（用户反馈，2026-12-11）。
@Test func aheadHelpDoesNotInviteMoreUse() throws {
    // 和用户截图里的一样：应剩 24%，实际剩 31%
    let pace = try #require(QuotaPace.weekly(weekly(0.31, resetIn: 1.66 * day), now: now))
    #expect(pace.level == .ahead)
    #expect(pace.text == "多剩 0.5 天")
    #expect(pace.help.contains("比平均进度多剩约 0.5 天的量"))
    #expect(pace.help.contains("剩余平摊到恢复前是每天 19%"))
    for phrase in ["多用", "可用", "可以"] {
        #expect(!pace.help.contains(phrase))
    }
}
