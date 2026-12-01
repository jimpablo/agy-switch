import Foundation
import Testing           // Apple 新一代测试框架 Swift Testing
@testable import AgyCore // @testable：测试时可以访问模块的内部内容

// 测试数据只用 example.com 这类虚构邮箱，绝不把真实账号写进代码仓库。

/// 来自网页的快照：百分比是整数换算来的，恢复时间是推算值。
/// 覆盖三种实测见过的情况：用了一部分、满额、周额度用完。
private let webSnapshot = QuotaSnapshot(
    email: "alice@example.com",
    fetchedAt: Date(timeIntervalSince1970: 1_796_000_000),
    source: .web,
    plan: "Google AI Ultra",
    detectedTier: .ultra5x,
    groups: [
        QuotaGroup(name: "Gemini Models", windows: [
            // 用了一部分：有比例，有说明文字，有推算的恢复时间
            QuotaWindow(kind: .weekly, remainingFraction: 0.56, status: .available,
                        detail: "You have used some of your weekly limit, it will fully refresh in 2 days, 14 hours.",
                        reset: ResetTime(date: Date(timeIntervalSince1970: 1_796_223_200), precision: .approximate)),
            // 满额：有比例，没有说明文字，没有恢复时间
            QuotaWindow(kind: .fiveHour, remainingFraction: 1.0, status: .available, detail: nil, reset: nil),
        ]),
        QuotaGroup(name: "Claude and GPT models", windows: [
            QuotaWindow(kind: .weekly, remainingFraction: 0.0, status: .exhausted,
                        detail: "You have hit your weekly limit, it refreshes in 2 days, 8 hours.",
                        reset: ResetTime(date: Date(timeIntervalSince1970: 1_796_201_600), precision: .approximate)),
            // 周额度用完：5 小时那一行没有比例（nil），也没有恢复时间
            QuotaWindow(kind: .fiveHour, remainingFraction: nil, status: .notApplicable,
                        detail: "You have hit your weekly limit, the 5-hour limit does not currently apply. Your weekly limit will fully refresh in 2 days, 8 hours.",
                        reset: nil),
        ]),
    ]
)

/// 来自本地 agy 的快照：比例是带小数的原始值，恢复时间是精确值。
private let cliSnapshot = QuotaSnapshot(
    email: "alice@example.com",
    fetchedAt: Date(timeIntervalSince1970: 1_796_000_000),
    source: .agyCLI,
    plan: nil,
    groups: [
        QuotaGroup(name: "Gemini Models", windows: [
            QuotaWindow(kind: .weekly, remainingFraction: 0.8554853200912476, status: .available,
                        detail: "You have used some of your weekly limit, it will fully refresh in 2 days, 17 hours.",
                        reset: ResetTime(date: Date(timeIntervalSince1970: 1_796_234_000), precision: .exact)),
            QuotaWindow(kind: .fiveHour, remainingFraction: 0.9869752526283264, status: .available,
                        detail: "You have used some of your 5-hour limit, it will fully refresh in 4 hours, 23 minutes.",
                        reset: ResetTime(date: Date(timeIntervalSince1970: 1_796_015_780), precision: .exact)),
        ]),
    ]
)

private func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return encoder
}

/// 参数化测试：同一段测试逻辑，对 arguments 里的每一份数据各跑一遍。
@Test(arguments: [webSnapshot, cliSnapshot])
func snapshotSurvivesJSONRoundTrip(_ original: QuotaSnapshot) throws {
    // 存盘时：Swift 数据 → JSON
    let json = try makeEncoder().encode(original)

    // 读盘时：JSON → Swift 数据
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let restored = try decoder.decode(QuotaSnapshot.self, from: json)

    // 转了一圈回来，必须和原来一模一样（包括小数精度和 nil）
    #expect(restored == original)
}

/// 设计文档约定：值为空（nil）时，JSON 里直接省略这个键。
@Test func nilFieldsAreOmittedFromJSON() throws {
    // detail 里故意带上 "reset" 这个词：如果只在整段文字里搜索单词，就会误报失败
    let window = QuotaWindow(kind: .fiveHour, remainingFraction: nil, status: .notApplicable,
                             detail: "The 5-hour limit will reset later.", reset: nil)
    let data = try makeEncoder().encode(window)

    // 把 JSON 解析成字典，按"键"来检查，而不是在整段文字里搜索单词。
    // #require：条件不成立就立刻停止这个测试（后面的检查没有意义了）；
    // #expect：条件不成立只记录失败，继续往下检查。
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(object.keys) == ["kind", "status", "detail"])
}
