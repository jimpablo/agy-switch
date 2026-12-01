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

/// 等级方案 A（DESIGN §6.2）：没有等级时用识别出的等级补上；用户设过的不覆盖，只提示不一致。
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
