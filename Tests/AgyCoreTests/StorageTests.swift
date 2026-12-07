import Foundation
import Testing
@testable import AgyCore

// 数据存储的测试：账号表、快照表，以及把它们存成 JSON 文件（DESIGN §6）。

private func snapshot(_ email: String, at seconds: TimeInterval, tier: Tier? = nil) -> QuotaSnapshot {
    QuotaSnapshot(email: email, fetchedAt: Date(timeIntervalSince1970: seconds), source: .web,
                  plan: "Google AI Ultra", detectedTier: tier, groups: [])
}

/// 每个测试用一个新的临时文件夹，互不干扰。
private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("AgySwitchTests-\(UUID().uuidString)")
}

// MARK: - 账号表

@Test func addsEachAccountOnceWithNormalizedEmail() {
    var list = AccountList()

    // 先执行、再检查：#expect 会把表达式包进闭包，里面不能调用 add 这种会修改 list 的方法
    let first = list.add(email: " Alice@Example.com ")
    let second = list.add(email: "alice@example.com")   // 已经有了，不重复添加

    #expect(first)
    #expect(!second)
    #expect(list.accounts == [Account(email: "alice@example.com")])
}

@Test func keepsAddingOrderAndRemovesByEmail() {
    var list = AccountList()
    list.add(email: "alice@example.com")
    list.add(email: "bob@example.com")
    list.add(email: "carol@example.com")

    list.remove(email: "BOB@example.com")

    #expect(list.accounts.map(\.email) == ["alice@example.com", "carol@example.com"])
}

/// 等级的规则（DESIGN §6.2）：没有等级时用识别出的等级补上；用户设过的不覆盖，只提示不一致。
@Test func fillsTierOnlyWhenNotSet() {
    var list = AccountList()
    list.add(email: "alice@example.com")

    list.fillTier(from: snapshot("alice@example.com", at: 0, tier: .ultra20x))
    #expect(list.account(for: "alice@example.com")?.tier == .ultra20x)

    list.setTier(.ultra5x, for: "alice@example.com")   // 用户手动改
    list.fillTier(from: snapshot("alice@example.com", at: 0, tier: .ultra20x))
    #expect(list.account(for: "alice@example.com")?.tier == .ultra5x)
    #expect(list.tierMismatch(with: snapshot("alice@example.com", at: 0, tier: .ultra20x)))
}

@Test func snapshotWithoutTierChangesNothing() {
    var list = AccountList()
    list.add(email: "alice@example.com")

    list.fillTier(from: snapshot("alice@example.com", at: 0, tier: nil))

    #expect(list.account(for: "alice@example.com")?.tier == nil)
    #expect(!list.tierMismatch(with: snapshot("alice@example.com", at: 0, tier: nil)))
}

/// accounts.json 就是一个数组；没有等级时省略 tier 这个键。
@Test func accountListIsStoredAsPlainArray() throws {
    let list = AccountList([Account(email: "alice@example.com", tier: .ultra5x), Account(email: "bob@example.com")])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

    let json = String(decoding: try encoder.encode(list), as: UTF8.self)

    #expect(json == #"[{"email":"alice@example.com","tier":"ultra5x"},{"email":"bob@example.com"}]"#)
}

// MARK: - 快照表

@Test func keepsOnlyTheLatestSnapshotPerAccount() {
    var list = SnapshotList()
    list.record(snapshot("alice@example.com", at: 100))
    list.record(snapshot("bob@example.com", at: 100))

    list.record(snapshot("alice@example.com", at: 200))

    #expect(list.snapshots.count == 2)
    #expect(list.latest(for: "ALICE@example.com")?.fetchedAt == Date(timeIntervalSince1970: 200))
}

/// 查询结果写入的先后顺序乱了（旧的后到）：保留新的。
@Test func olderSnapshotDoesNotReplaceNewer() {
    var list = SnapshotList()
    list.record(snapshot("alice@example.com", at: 200))

    list.record(snapshot("alice@example.com", at: 100))

    #expect(list.latest(for: "alice@example.com")?.fetchedAt == Date(timeIntervalSince1970: 200))
}

@Test func removesSnapshotsOfDeletedAccount() {
    var list = SnapshotList()
    list.record(snapshot("alice@example.com", at: 100))

    list.remove(email: "alice@example.com")

    #expect(list.latest(for: "alice@example.com") == nil)
}

// MARK: - 沿用上次的恢复时间

private let hour: TimeInterval = 3_600
private let day: TimeInterval = 86_400
private let carryStart = Date(timeIntervalSince1970: 1_796_000_000)
private let usedSomeWeekly = "You have used some of your weekly limit, it will fully refresh in 5 days, 21 hours."
private let blockedWeekly = "You have hit your 5-hour limit, so the weekly limit does not currently apply. Your 5-hour limit will refresh in 2 hours, 9 minutes."

/// Gemini 组的一次查询：周额度 + 5 小时额度。
private func geminiSnapshot(at time: Date, weekly: QuotaWindow, fiveHour: QuotaWindow) -> QuotaSnapshot {
    QuotaSnapshot(email: "alice@example.com", fetchedAt: time, source: .web, plan: "Google AI Ultra",
                  groups: [QuotaGroup(name: "Gemini Models", windows: [weekly, fiveHour])])
}

private func weekly(_ fraction: Double?, _ status: QuotaWindow.Status = .available,
                    detail: String?, resetAt: Date?) -> QuotaWindow {
    QuotaWindow(kind: .weekly, remainingFraction: fraction, status: status, detail: detail,
                reset: resetAt.map { ResetTime(date: $0, precision: .approximate) })
}

private let fiveHourUsedSome = QuotaWindow(kind: .fiveHour, remainingFraction: 0.5, status: .available,
                                           detail: "You have used some of your 5-hour limit, it will fully refresh in 1 hour, 3 minutes.",
                                           reset: ResetTime(date: carryStart.addingTimeInterval(hour), precision: .approximate))
private let fiveHourHit = QuotaWindow(kind: .fiveHour, remainingFraction: 0, status: .exhausted,
                                      detail: "You have hit your 5-hour limit, it will refresh in 2 hours, 9 minutes.",
                                      reset: ResetTime(date: carryStart.addingTimeInterval(3 * hour), precision: .approximate))

/// 先查到周额度"用了一部分"（有恢复时间），之后 5 小时额度用完、页面不再给周额度的时间：
/// 记录第二次查询时，周额度沿用第一次的恢复时间。
private func recordTwice(first: QuotaWindow, then second: QuotaWindow, after interval: TimeInterval = hour)
    -> QuotaWindow? {
    var list = SnapshotList()
    list.record(geminiSnapshot(at: carryStart, weekly: first, fiveHour: fiveHourUsedSome))
    list.record(geminiSnapshot(at: carryStart.addingTimeInterval(interval), weekly: second, fiveHour: fiveHourHit))
    return list.latest(for: "alice@example.com")?.groups.first?.windows.first
}

@Test func blockedWeeklyKeepsTheLastKnownReset() {
    let reset = carryStart.addingTimeInterval(5 * day)
    let window = recordTwice(first: weekly(0.5, detail: usedSomeWeekly, resetAt: reset),
                             then: weekly(0.41, detail: blockedWeekly, resetAt: nil))
    #expect(window?.reset == ResetTime(date: reset, precision: .approximate))
    #expect(window?.remainingFraction == 0.41)        // 数字和说明文字都是这次查到的
    #expect(window?.detail == blockedWeekly)
}

/// 上次是本地 agy 的精确小数（0.4123），这次网页四舍五入成 41%：不算"变多"，照样沿用。
@Test func roundedPercentStillCountsAsSameRound() {
    let reset = carryStart.addingTimeInterval(5 * day)
    let window = recordTwice(first: weekly(0.4123, detail: usedSomeWeekly, resetAt: reset),
                             then: weekly(0.41, detail: blockedWeekly, resetAt: nil))
    #expect(window?.reset?.date == reset)
}

/// 不沿用的情况：(上次的周额度, 这次的周额度, 两次相隔)
private let notCarriedCases: [(QuotaWindow, QuotaWindow, TimeInterval)] = [
    // 上次的恢复时间已经过了：现在是新的一轮
    (weekly(0.5, detail: usedSomeWeekly, resetAt: carryStart.addingTimeInterval(2 * hour)),
     weekly(0.41, detail: blockedWeekly, resetAt: nil), 3 * hour),
    // 剩余变多了：中间恢复过
    (weekly(0.3, detail: usedSomeWeekly, resetAt: carryStart.addingTimeInterval(5 * day)),
     weekly(0.41, detail: blockedWeekly, resetAt: nil), hour),
    // 上次就没有恢复时间（满额，还没用过）
    (weekly(1, detail: nil, resetAt: nil),
     weekly(0.41, detail: blockedWeekly, resetAt: nil), hour),
    // 这次是满额（没有说明文字）：本来就没有恢复时间
    (weekly(0.996, detail: usedSomeWeekly, resetAt: carryStart.addingTimeInterval(5 * day)),
     weekly(1, detail: nil, resetAt: nil), hour),
]

@Test(arguments: notCarriedCases)
func lastResetIsNotCarriedOver(first: QuotaWindow, second: QuotaWindow, interval: TimeInterval) {
    #expect(recordTwice(first: first, then: second, after: interval)?.reset == nil)
}

/// 周额度用完时，5 小时额度"暂不适用"：不沿用 5 小时额度以前的恢复时间（那一格只写"暂不适用"）。
@Test func notApplicableFiveHourGetsNoCarriedReset() {
    var list = SnapshotList()
    let weeklyUsed = weekly(0.2, detail: usedSomeWeekly, resetAt: carryStart.addingTimeInterval(5 * day))
    list.record(geminiSnapshot(at: carryStart, weekly: weeklyUsed, fiveHour: fiveHourUsedSome))
    let weeklyHit = weekly(0, .exhausted, detail: "You have hit your weekly limit, it refreshes in 5 days, 20 hours.",
                           resetAt: carryStart.addingTimeInterval(5 * day))
    let fiveHourNotApplicable = QuotaWindow(kind: .fiveHour, remainingFraction: nil, status: .notApplicable,
                                            detail: "You have hit your weekly limit, the 5-hour limit does not currently apply.",
                                            reset: nil)
    list.record(geminiSnapshot(at: carryStart.addingTimeInterval(600), weekly: weeklyHit, fiveHour: fiveHourNotApplicable))

    #expect(list.latest(for: "alice@example.com")?.groups.first?.windows.last?.reset == nil)
}

// MARK: - JSON 文件

@Test func missingFileLoadsAsNothing() throws {
    let file = JSONFile<AccountList>(url: temporaryDirectory().appendingPathComponent("accounts.json"))
    #expect(try file.load() == nil)   // 第一次启动：还没有文件
}

@Test func savedFileLoadsBack() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = JSONFile<SnapshotList>(url: directory.appendingPathComponent("nested/snapshots.json"))
    var list = SnapshotList()
    list.record(snapshot("alice@example.com", at: 1_796_000_000, tier: .ultra5x))

    try file.save(list)   // 文件夹不存在时会自动创建

    #expect(try file.load() == list)
    // 文件是给人也能看懂的：日期是 ISO 8601 文字，有换行缩进
    let text = try String(contentsOf: file.url, encoding: .utf8)
    #expect(text.contains(#""fetchedAt" : "2026-11-30T00:53:20Z""#))
}

@Test func corruptedFileIsReported() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("accounts.json")
    try Data("not json".utf8).write(to: url)

    // 文件坏了要报错，而不是当成"没有账号"——否则下一次保存会把用户的账号表覆盖掉
    #expect(throws: (any Error).self) {
        try JSONFile<AccountList>(url: url).load()
    }
}

/// 拖动调整顺序：参数和 SwiftUI 的 onMove 一样（destination 是移动前的位置）。
@Test(arguments: [
    ([0], 3, ["b", "c", "a", "d"]),        // 第一行拖到第三行后面
    ([3], 0, ["d", "a", "b", "c"]),        // 最后一行拖到最前面
    ([1, 3], 0, ["b", "d", "a", "c"]),     // 一次拖两行（比如把两个 20x 拖到最前面）
    ([2], 2, ["a", "b", "c", "d"]),        // 放回原处
])
func movesAccounts(source: [Int], destination: Int, expected: [String]) {
    var list = AccountList(["a", "b", "c", "d"].map { Account(email: "\($0)@example.com") })
    list.move(fromOffsets: IndexSet(source), toOffset: destination)
    #expect(list.accounts.map(\.email) == expected.map { "\($0)@example.com" })
}
