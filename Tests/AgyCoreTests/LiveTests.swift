import Foundation
import Testing
@testable import AgyCore

// 真实环境测试：真的打开 Chrome、调用 cua-driver。默认不运行（平时的 swift test 会跳过）。
//
// 运行方式（邮箱只放在环境变量里，绝不写进代码仓库）：
//   AGY_LIVE_EMAIL=<已登记的邮箱> swift test --filter liveWebQuotaProbe
//
// 要求：CuaDriver.app 在运行；该邮箱在 Chrome 里有对应的 profile。
// 输出里不打印邮箱，只打印额度。

private let liveEmail = ProcessInfo.processInfo.environment["AGY_LIVE_EMAIL"]

@Test(.enabled(if: liveEmail != nil, "需要设置 AGY_LIVE_EMAIL"))
func liveWebQuotaProbe() async throws {
    let email = try #require(liveEmail)
    let started = Date()

    let result = try await WebQuotaProbe.live().fetch(email: email)

    let seconds = Date().timeIntervalSince(started)
    print("用时 \(String(format: "%.1f", seconds)) 秒；标签页已关闭：\(result.closedOwnTab)")
    print("套餐：\(result.snapshot.plan ?? "-")；识别等级：\(result.snapshot.detectedTier.map(\.rawValue) ?? "-")")
    for group in result.snapshot.groups {
        for window in group.windows {
            let percent = window.remainingFraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "-"
            let reset = window.reset.map { "约 \(Int($0.date.timeIntervalSince(result.snapshot.fetchedAt) / 60)) 分钟后恢复" } ?? ""
            print("  \(group.name) / \(window.kind.rawValue): \(percent) \(window.status.rawValue) \(reset)")
        }
    }

    #expect(result.closedOwnTab)
    #expect(result.snapshot.groups.map(\.name) == ["Gemini Models", "Claude and GPT models"])
}
