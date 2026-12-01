import Foundation
import Testing           // Apple 新一代测试框架 Swift Testing
@testable import AgyCore // @testable：测试时可以访问模块的内部内容

/// 测试数据只用 example.com 这类虚构邮箱，绝不把真实账号写进代码仓库。
@Test func snapshotSurvivesJSONRoundTrip() throws {
    let original = QuotaSnapshot(
        email: "alice@example.com",
        fetchedAt: Date(timeIntervalSince1970: 1_796_000_000),
        source: .web,
        plan: "Google AI Ultra",
        groups: [
            QuotaGroup(name: "Gemini Models", windows: [
                QuotaWindow(kind: .weekly, remainingPercent: 56,
                            detail: "You have used some of your weekly limit, it will fully refresh in 2 days, 14 hours.",
                            approximateResetAt: nil),
                QuotaWindow(kind: .fiveHour, remainingPercent: 100, detail: nil, approximateResetAt: nil),
            ]),
            // 周额度用完的情况：5 小时那一行没有百分比（nil），要确保存盘后仍是 nil
            QuotaGroup(name: "Claude and GPT models", windows: [
                QuotaWindow(kind: .weekly, remainingPercent: 0,
                            detail: "You have hit your weekly limit, it refreshes in 2 days, 8 hours.",
                            approximateResetAt: Date(timeIntervalSince1970: 1_796_201_600)),
                QuotaWindow(kind: .fiveHour, remainingPercent: nil,
                            detail: "You have hit your weekly limit, the 5-hour limit does not currently apply. Your weekly limit will fully refresh in 2 days, 8 hours.",
                            approximateResetAt: nil),
            ]),
        ]
    )

    // 存盘时：Swift 数据 → JSON
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let json = try encoder.encode(original)

    // 读盘时：JSON → Swift 数据
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let restored = try decoder.decode(QuotaSnapshot.self, from: json)

    // 转了一圈回来，必须和原来一模一样
    #expect(restored == original)
}
