import Foundation
import Testing
@testable import AgyCore

// QuotaPageParser 的测试：输入是额度页网页内容区的元素列表，输出是解析好的额度。
// 样例来自真实页面（已脱敏），见 Fixtures/README.md。

/// 固定的查询时间：推算恢复时间 = 查询时间 + 说明文字里的相对时间。
private let fetchedAt = Date(timeIntervalSince1970: 1_796_000_000)

/// 期望的推算恢复时间，例如 at(days: 2, hours: 1) = 查询时间 + 2 天 1 小时。
private func at(days: Int = 0, hours: Int = 0, minutes: Int = 0) -> ResetTime {
    let seconds = days * 86_400 + hours * 3_600 + minutes * 60
    return ResetTime(date: fetchedAt.addingTimeInterval(TimeInterval(seconds)), precision: .approximate)
}

// MARK: - 正常页面

@Test func parsesAccountInUse() throws {
    let page = try QuotaPageParser.parse(loadPageElements("quota-page-in-use"), fetchedAt: fetchedAt)

    #expect(page.accountEmail == "alice@example.com")
    #expect(page.plan == "Google AI Ultra")
    #expect(page.detectedTier == .ultra5x)
    #expect(page.groups == [
        QuotaGroup(name: "Gemini Models", windows: [
            QuotaWindow(kind: .weekly, remainingFraction: 0.08, status: .available,
                        detail: "You have used some of your weekly limit, it will fully refresh in 2 days, 1 hour.",
                        reset: at(days: 2, hours: 1)),
            QuotaWindow(kind: .fiveHour, remainingFraction: 0.94, status: .available,
                        detail: "You have used some of your 5-hour limit, it will fully refresh in 1 hour, 20 minutes.",
                        reset: at(hours: 1, minutes: 20)),
        ]),
        QuotaGroup(name: "Claude and GPT models", windows: [
            QuotaWindow(kind: .weekly, remainingFraction: 0.24, status: .available,
                        detail: "You have used some of your weekly limit, it will fully refresh in 1 day, 8 hours.",
                        reset: at(days: 1, hours: 8)),
            // 满额：没有说明文字，也没有恢复时间
            QuotaWindow(kind: .fiveHour, remainingFraction: 1.0, status: .available, detail: nil, reset: nil),
        ]),
    ])
}

@Test func parsesBothGroupsExhausted() throws {
    let page = try QuotaPageParser.parse(loadPageElements("quota-page-both-exhausted"), fetchedAt: fetchedAt)

    #expect(page.accountEmail == "bob@example.com")
    #expect(page.detectedTier == .ultra5x)
    #expect(page.groups.map(\.name) == ["Gemini Models", "Claude and GPT models"])

    let gemini = try #require(page.groups.first)
    #expect(gemini.windows == [
        QuotaWindow(kind: .weekly, remainingFraction: 0.0, status: .exhausted,
                    detail: "You have hit your weekly limit, it refreshes in 2 days, 2 hours. If on a supported paid plan, you can use AI credits in the interim or upgrade to a higher tier.",
                    reset: at(days: 2, hours: 2)),
        // 周额度用完：5 小时额度"暂不适用"，没有百分比，也不推算恢复时间
        QuotaWindow(kind: .fiveHour, remainingFraction: nil, status: .notApplicable,
                    detail: "You have hit your weekly limit, the 5-hour limit does not currently apply. Your weekly limit will fully refresh in 2 days, 2 hours.",
                    reset: nil),
    ])

    let claude = try #require(page.groups.last)
    #expect(claude.windows.map(\.status) == [.exhausted, .notApplicable])
    #expect(claude.windows.first?.reset == at(days: 1, hours: 1))
}

// MARK: - 2026-12-21 改版后的页面：额度单独成了设置里的 "Usage" 页

/// 改版后额度行的写法没变，变的是面板标题（"Models & Usage" → "Usage"）和设置侧栏。
/// 这个样例带背景内容，末尾还多一句 "Usage settings loaded"（读屏播报，加载完后会消失）。
@Test func parsesUsageScreen() throws {
    let page = try QuotaPageParser.parse(loadPageElements("quota-page-usage"), fetchedAt: fetchedAt)

    #expect(page.accountEmail == "alice@example.com")
    #expect(page.plan == "Google AI Ultra")
    #expect(page.detectedTier == .ultra5x)
    #expect(page.groups == [
        QuotaGroup(name: "Gemini Models", windows: [
            QuotaWindow(kind: .weekly, remainingFraction: 0.32, status: .available,
                        detail: "You have used some of your weekly limit, it will fully refresh in 5 days, 1 hour.",
                        reset: at(days: 5, hours: 1)),
            QuotaWindow(kind: .fiveHour, remainingFraction: 0.99, status: .available,
                        detail: "You have used some of your 5-hour limit, it will fully refresh in 4 hours, 58 minutes.",
                        reset: at(hours: 4, minutes: 58)),
        ]),
        QuotaGroup(name: "Claude and GPT models", windows: [
            // 显示 100% 但说 "used some"：四舍五入，确实用过
            QuotaWindow(kind: .weekly, remainingFraction: 1.0, status: .available,
                        detail: "You have used some of your weekly limit, it will fully refresh in 2 days, 11 hours.",
                        reset: at(days: 2, hours: 11)),
            QuotaWindow(kind: .fiveHour, remainingFraction: 1.0, status: .available, detail: nil, reset: nil),
        ]),
    ])
}

@Test func parsesUsageScreen20xExhausted() throws {
    let page = try QuotaPageParser.parse(loadPageElements("quota-page-usage-20x-exhausted"), fetchedAt: fetchedAt)

    #expect(page.accountEmail == "carol@example.com")
    #expect(page.detectedTier == .ultra20x)
    #expect(page.groups.first?.windows.map(\.remainingFraction) == [0.08, 0.98])
    #expect(page.groups.last?.windows == [
        QuotaWindow(kind: .weekly, remainingFraction: 0.0, status: .exhausted,
                    detail: "You have hit your weekly limit, it refreshes in 3 days, 5 hours. If on a supported paid plan, you can use AI credits in the interim or upgrade to a higher tier.",
                    reset: at(days: 3, hours: 5)),
        QuotaWindow(kind: .fiveHour, remainingFraction: nil, status: .notApplicable,
                    detail: "You have hit your weekly limit, the 5-hour limit does not currently apply. Your weekly limit will fully refresh in 3 days, 5 hours.",
                    reset: nil),
    ])
}

/// 只认完整的面板标题：以 "Usage" 开头的其他标题不算。
@Test(arguments: ["Usage statistics", "Usage Refresh", "Models"])
func otherHeadingsAreNotThePanel(heading: String) {
    let elements = [
        PageElement(role: "AXHeading", text: heading),
        PageElement(role: "AXHeading", text: "Gemini Models"),
    ]
    #expect(throws: QuotaPageError.settingsPanelNotOpen) {
        try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)
    }
}

/// 把样例里的说明文字和百分比换掉，造出样例里没有的状态。
private func replacingTexts(in fixture: String, _ replacements: [String: String]) throws -> [PageElement] {
    try loadPageElements(fixture).map { PageElement(role: $0.role, text: replacements[$0.text] ?? $0.text) }
}

private let geminiWeeklyUsedSome = "You have used some of your weekly limit, it will fully refresh in 2 days, 1 hour."
private let geminiFiveHourUsedSome = "You have used some of your 5-hour limit, it will fully refresh in 1 hour, 20 minutes."
private let fiveHourHitOnWeeklyRow = "You have hit your 5-hour limit, so the weekly limit does not currently apply. Your 5-hour limit will refresh in 2 hours, 9 minutes."
private let fiveHourHit = "You have hit your 5-hour limit, it will refresh in 2 hours, 9 minutes. If on a supported paid plan, you can use AI credits in the interim."

/// 5 小时额度用完（2026-12-07 实测的写法）：周额度那一行的说明文字也以 "You have hit your" 开头，
/// 但周额度自己没用完，网页照常显示它的百分比，所以是普通的剩余；
/// 句子里的时间是 5 小时额度的，不能当成周额度的恢复时间。
@Test func fiveHourHitLeavesWeeklyRemaining() throws {
    let elements = try replacingTexts(in: "quota-page-in-use", [
        geminiWeeklyUsedSome: fiveHourHitOnWeeklyRow,
        geminiFiveHourUsedSome: fiveHourHit,
        "94%": "0%",
    ])
    let page = try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)

    #expect(page.groups.first?.windows == [
        QuotaWindow(kind: .weekly, remainingFraction: 0.08, status: .available,
                    detail: fiveHourHitOnWeeklyRow, reset: nil),
        QuotaWindow(kind: .fiveHour, remainingFraction: 0.0, status: .exhausted,
                    detail: fiveHourHit, reset: at(hours: 2, minutes: 9)),
    ])
}

/// 没见过的句子，或者句子出现在不对应的行（周额度那一行说 5 小时额度用完）：报错，不猜。
@Test(arguments: [
    [geminiWeeklyUsedSome: "You have hit your monthly limit, it refreshes in 2 days, 1 hour."],
    [geminiWeeklyUsedSome: fiveHourHit],
    [geminiFiveHourUsedSome: fiveHourHitOnWeeklyRow],
])
func unknownOrMisplacedDetailIsUnrecognized(replacements: [String: String]) throws {
    let elements = try replacingTexts(in: "quota-page-in-use", replacements)
    #expect(throws: QuotaPageError.unrecognizedLayout) {
        try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)
    }
}

/// 页面显示 0%，但说明文字是 "used some"：只是四舍五入，并没有用完。
@Test func roundedZeroPercentIsNotExhausted() throws {
    let page = try QuotaPageParser.parse(loadPageElements("quota-page-20x-rounding"), fetchedAt: fetchedAt)

    #expect(page.accountEmail == "carol@example.com")
    #expect(page.detectedTier == .ultra20x)

    let claudeWeekly = try #require(page.groups.last?.windows.first)
    #expect(claudeWeekly.remainingFraction == 0.0)
    #expect(claudeWeekly.status == .available)
    #expect(claudeWeekly.reset == at(days: 3, hours: 20))
}

/// 2026-12-06 实际读到的写法：套餐名和 "Your plan:" 在同一个元素里（"Your plan: Google AI Ultra"），
/// 下一个元素才是套餐说明。样例是早先的写法（两个元素），这里把它们合并成现在的样子。
@Test(arguments: [("quota-page-in-use", Tier.ultra5x), ("quota-page-20x-rounding", .ultra20x)])
func planOnTheSameLineAsLabel(fixture: String, tier: Tier) throws {
    var elements = try loadPageElements(fixture)
    let label = try #require(elements.firstIndex { $0.text == "Your plan:" })
    elements[label] = PageElement(role: "AXStaticText", text: "Your plan: \(elements[label + 1].text)")
    elements.remove(at: label + 1)

    let page = try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)

    #expect(page.plan == "Google AI Ultra")
    #expect(page.detectedTier == tier)
}

/// 套餐说明文字认不出时，等级为空（交给用户选择），但不影响额度解析。
@Test func unknownPlanTextGivesNoTier() throws {
    var elements = try loadPageElements("quota-page-in-use")
    elements = elements.map {
        $0.text.hasPrefix("You can upgrade") ? PageElement(role: $0.role, text: "Some new plan description.") : $0
    }
    let page = try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)

    #expect(page.detectedTier == nil)
    #expect(page.groups.count == 2)
}

// MARK: - 异常页面：宁可明确报错，也不能猜

@Test func settingsPanelNotOpenIsReported() throws {
    let elements = try loadPageElements("quota-page-settings-not-open")
    #expect(throws: QuotaPageError.settingsPanelNotOpen) {
        try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)
    }
}

/// 设置面板打开了，但显示的是别的设置页：2026-12-21 改版后，旧地址 `settingsScreen=Models` 打开的就是这样的模型设置页。
/// 不能报"面板没打开"（那会让用户去做首次设置），要说清楚是网页变了。
@Test func otherSettingsScreenIsReported() throws {
    let elements = try loadPageElements("quota-page-models-screen")
    #expect(throws: QuotaPageError.otherSettingsScreen) {
        try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)
    }
}

@Test func noQuotaInformationIsReported() {
    let elements = [
        PageElement(role: "AXHeading", text: "Usage Refresh quota and credits data"),
        PageElement(role: "AXStaticText", text: "No quota information available."),
    ]
    #expect(throws: QuotaPageError.noQuotaInformation) {
        try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)
    }
}

/// 页面改版（或不是英文）：面板还在，但认不出额度行。
@Test func changedWordingIsUnrecognized() {
    let elements = [
        PageElement(role: "AXHeading", text: "Usage Refresh quota and credits data"),
        PageElement(role: "AXHeading", text: "Gemini Models"),
        PageElement(role: "AXStaticText", text: "Weekly quota left"),
        PageElement(role: "AXStaticText", text: "56%"),
    ]
    #expect(throws: QuotaPageError.unrecognizedLayout) {
        try QuotaPageParser.parse(elements, fetchedAt: fetchedAt)
    }
}

// MARK: - 相对时间

/// 调研中见过的所有写法：单数 / 复数，只有分钟。
/// 显式写出类型：如果直接把这些带算式的元组写进 @Test(arguments:)，
/// 编译器要自己推断类型，组合太多会报 "unable to type-check this expression in reasonable time"。
private let durationCases: [(text: String, seconds: Int)] = [
    ("2 days, 14 hours", 2 * 86_400 + 14 * 3_600),
    ("6 days, 10 hours", 6 * 86_400 + 10 * 3_600),
    ("1 day, 1 hour", 86_400 + 3_600),
    ("4 hours, 4 minutes", 4 * 3_600 + 4 * 60),
    ("1 hour, 20 minutes", 3_600 + 20 * 60),
    ("23 minutes", 23 * 60),
]

@Test(arguments: durationCases)
func parsesRelativeDuration(text: String, seconds: Int) {
    #expect(QuotaPageParser.duration(from: text) == TimeInterval(seconds))
}

/// 认不出的写法返回 nil，而不是返回一个错误的时间。
@Test(arguments: ["soon", "", "2 weeks", "two days"])
func rejectsUnknownDuration(text: String) {
    #expect(QuotaPageParser.duration(from: text) == nil)
}
