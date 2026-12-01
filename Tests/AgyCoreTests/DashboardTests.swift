import Foundation
import Testing
@testable import AgyCore

// Dashboard（看板的"大脑"）的测试：刷新规则、刷新全部、存盘。
// @MainActor：Dashboard 属于主线程（界面线程），测试也在主线程上运行。

// MARK: - 测试工具

private let now = Date(timeIntervalSince1970: 1_796_000_000)

/// 假的额度查询：按邮箱返回事先准备好的结果，记下查了谁。
/// onFetch：查询进行到一半时要做的事（比如在这时候再点一次刷新）。
private actor FakeFetcher: QuotaFetching {
    private(set) var calls: [String] = []
    private var results: [String: Result<WebQuotaResult, WebQuotaError>]
    private var onFetch: (@Sendable (String) async -> Void)?

    init(_ results: [String: Result<WebQuotaResult, WebQuotaError>]) {
        self.results = results
    }

    func setOnFetch(_ action: @escaping @Sendable (String) async -> Void) {
        onFetch = action
    }

    func fetch(email: String) async throws -> WebQuotaResult {
        calls.append(email)
        await onFetch?(email)
        return try results[email, default: .failure(.tabNotFound)].get()
    }
}

/// 记录等待了多久（测试里不真的等）。
private actor SleepLog {
    private(set) var durations: [Duration] = []
    func add(_ duration: Duration) { durations.append(duration) }
}

private func fetched(_ email: String, at date: Date = now, tier: Tier? = .ultra5x,
                     closedOwnTab: Bool = true) -> Result<WebQuotaResult, WebQuotaError> {
    .success(WebQuotaResult(
        snapshot: QuotaSnapshot(email: email, fetchedAt: date, source: .web, plan: "Google AI Ultra",
                                detectedTier: tier, groups: []),
        closedOwnTab: closedOwnTab))
}

/// 每个测试一个新的临时数据文件夹。
private func temporaryData() -> AppData {
    AppData(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgySwitchTests-\(UUID().uuidString)"))
}

@MainActor
private func makeDashboard(_ fetcher: FakeFetcher, data: AppData, emails: [String],
                           sleepLog: SleepLog = SleepLog()) -> Dashboard {
    let dashboard = Dashboard(data: data, fetcher: fetcher, environment: DashboardEnvironment(
        now: { now },
        sleep: { await sleepLog.add($0) },
        spacing: { .seconds(4) }))
    for email in emails { dashboard.addAccount(email: email) }
    return dashboard
}

// MARK: - 单个刷新

@MainActor
@Test func refreshSavesSnapshotAndFillsTier() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com", tier: .ultra20x)])
    let dashboard = makeDashboard(fetcher, data: data, emails: ["alice@example.com"])

    let outcome = await dashboard.refresh("alice@example.com")

    #expect(outcome == .fetched)
    #expect(dashboard.snapshots.latest(for: "alice@example.com")?.fetchedAt == now)
    #expect(dashboard.accounts.account(for: "alice@example.com")?.tier == .ultra20x)
    #expect(dashboard.status(of: "alice@example.com") == .idle)
    // 已经存盘：重新读文件，内容一样
    #expect(try data.snapshots.load() == dashboard.snapshots)
    #expect(try data.accounts.load() == dashboard.accounts)
}

/// 1 分钟内重复点：直接用上次的结果，不再打开浏览器（DESIGN §4 频率保护）。
@MainActor
@Test func refreshWithinOneMinuteReusesLastResult() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com", at: now.addingTimeInterval(-30))])
    let dashboard = makeDashboard(fetcher, data: data, emails: ["alice@example.com"])

    let first = await dashboard.refresh("alice@example.com")    // 30 秒前查的
    let second = await dashboard.refresh("alice@example.com")

    #expect(first == .fetched)
    #expect(second == .recent)
    #expect(await fetcher.calls.count == 1)
}

/// 查询失败：保留上一次的结果，这一行显示原因。
@MainActor
@Test func failureKeepsLastResultAndExplains() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": .failure(.panelNotOpen)])
    let dashboard = makeDashboard(fetcher, data: data, emails: ["alice@example.com"])

    let outcome = await dashboard.refresh("alice@example.com")

    #expect(outcome == .failed)
    #expect(dashboard.status(of: "alice@example.com") == .failed(QuotaDisplay.message(for: WebQuotaError.panelNotOpen)))
}

@MainActor
@Test func tabLeftOpenIsShown() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com", closedOwnTab: false)])
    let dashboard = makeDashboard(fetcher, data: data, emails: ["alice@example.com"])

    await dashboard.refresh("alice@example.com")

    #expect(dashboard.status(of: "alice@example.com") == .tabLeftOpen)
}

/// 同一时间只查一个号：正在查 alice 时点 bob 的刷新，直接返回"忙"。
@MainActor
@Test func onlyOneRefreshAtATime() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com"),
                               "bob@example.com": fetched("bob@example.com")])
    let dashboard = makeDashboard(fetcher, data: data, emails: ["alice@example.com", "bob@example.com"])
    let outcomes = OutcomeLog()
    await fetcher.setOnFetch { _ in
        await outcomes.add(await dashboard.refresh("bob@example.com"))   // 查 alice 的过程中点 bob
    }

    await dashboard.refresh("alice@example.com")

    #expect(await outcomes.items == [.busy])
    #expect(await fetcher.calls == ["alice@example.com"])
}

private actor OutcomeLog {
    private(set) var items: [RefreshOutcome] = []
    func add(_ outcome: RefreshOutcome) { items.append(outcome) }
}

// MARK: - 刷新全部

/// 按添加顺序逐个查；只在两次真正的查询之间等待间隔；1 分钟内查过的跳过。
@MainActor
@Test func refreshAllGoesOneByOneWithSpacing() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let emails = ["a@example.com", "b@example.com", "c@example.com", "d@example.com"]
    let fetcher = FakeFetcher(Dictionary(uniqueKeysWithValues: emails.map { ($0, fetched($0)) }))
    let sleepLog = SleepLog()
    let dashboard = makeDashboard(fetcher, data: data, emails: emails, sleepLog: sleepLog)
    await dashboard.refresh("b@example.com")   // b 刚查过，刷新全部时跳过

    await dashboard.refreshAll()

    #expect(await fetcher.calls == ["b@example.com", "a@example.com", "c@example.com", "d@example.com"])
    #expect(await sleepLog.durations == [.seconds(4), .seconds(4)])   // a→c、c→d 之间各等一次
    #expect(dashboard.refreshAllProgress == nil)
    #expect(emails.allSatisfy { dashboard.status(of: $0) == .idle })
}

/// 取消：查完当前这个号就停下，还在排队的恢复成普通状态。
@MainActor
@Test func cancelStopsAfterCurrentAccount() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let emails = ["a@example.com", "b@example.com", "c@example.com"]
    let fetcher = FakeFetcher(Dictionary(uniqueKeysWithValues: emails.map { ($0, fetched($0)) }))
    let dashboard = makeDashboard(fetcher, data: data, emails: emails)
    await fetcher.setOnFetch { _ in await dashboard.cancelRefreshAll() }

    await dashboard.refreshAll()

    #expect(await fetcher.calls == ["a@example.com"])
    #expect(dashboard.status(of: "b@example.com") == .idle)
    #expect(!dashboard.isRefreshing)
}

/// 刷新全部进行中：每个号排队时显示"等待"，进度随之更新。
@MainActor
@Test func refreshAllShowsProgress() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let emails = ["a@example.com", "b@example.com"]
    let fetcher = FakeFetcher(Dictionary(uniqueKeysWithValues: emails.map { ($0, fetched($0)) }))
    let dashboard = makeDashboard(fetcher, data: data, emails: emails)
    let seen = ProgressLog()
    await fetcher.setOnFetch { email in
        await seen.add(email, await dashboard.refreshAllProgress, await dashboard.status(of: "b@example.com"))
    }

    await dashboard.refreshAll()

    #expect(await seen.items == [
        .init(email: "a@example.com", progress: RefreshProgress(done: 0, total: 2), bStatus: .waiting),
        .init(email: "b@example.com", progress: RefreshProgress(done: 1, total: 2), bStatus: .refreshing),
    ])
}

private actor ProgressLog {
    struct Item: Equatable {
        let email: String
        let progress: RefreshProgress?
        let bStatus: RowStatus
    }

    private(set) var items: [Item] = []
    func add(_ email: String, _ progress: RefreshProgress?, _ bStatus: RowStatus) {
        items.append(Item(email: email, progress: progress, bStatus: bStatus))
    }
}

// MARK: - 当前账号和切换

/// 登录成功：记为当前账号并存盘（DESIGN §8.3：当前账号 = 最后一次通过本工具登录的号）。
@MainActor
@Test func recordLoginMarksCurrentAccount() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = makeDashboard(FakeFetcher([:]), data: data, emails: ["alice@example.com", "bob@example.com"])

    dashboard.recordLogin(email: "Bob@Example.com")

    #expect(dashboard.current == CurrentAccount(email: "bob@example.com", since: now))
    #expect(dashboard.isCurrent("bob@example.com"))
    #expect(!dashboard.isCurrent("alice@example.com"))
    #expect(try data.current.load() == dashboard.current)
    #expect(dashboard.accounts.accounts.count == 2)
}

/// 登录上的是账号表里没有的邮箱：加进账号表（DESIGN §8.1 第 7 步）。
@MainActor
@Test func recordLoginAddsNewAccount() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = makeDashboard(FakeFetcher([:]), data: data, emails: ["alice@example.com"])

    dashboard.recordLogin(email: "carol@example.com")

    #expect(dashboard.accounts.accounts.map(\.email) == ["alice@example.com", "carol@example.com"])
    #expect(dashboard.isCurrent("carol@example.com"))
}

/// 切换进行中不能刷新：查额度的流程认新标签页，可能把登录用的标签页当成自己的。
@MainActor
@Test func refreshWaitsForSwitchToFinish() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com")])
    let dashboard = makeDashboard(fetcher, data: data, emails: ["alice@example.com"])

    #expect(dashboard.beginSwitch())
    #expect(!dashboard.beginSwitch())   // 同一时间只有一个切换
    let outcome = await dashboard.refresh("alice@example.com")
    await dashboard.refreshAll()
    dashboard.endSwitch()

    #expect(outcome == .busy)
    #expect(await fetcher.calls.isEmpty)
    #expect(await dashboard.refresh("alice@example.com") == .fetched)
}

/// 刷新进行中不能开始切换。
@MainActor
@Test func switchWaitsForRefreshToFinish() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com")])
    let dashboard = makeDashboard(fetcher, data: data, emails: ["alice@example.com"])
    let attempts = SwitchLog()
    await fetcher.setOnFetch { _ in await attempts.add(await dashboard.beginSwitch()) }

    await dashboard.refresh("alice@example.com")

    #expect(await attempts.items == [false])
    #expect(!dashboard.isSwitching)
}

private actor SwitchLog {
    private(set) var items: [Bool] = []
    func add(_ started: Bool) { items.append(started) }
}

// MARK: - 账号和存盘

@MainActor
@Test func loadsSavedData() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com")])
    let first = makeDashboard(fetcher, data: data, emails: ["alice@example.com"])
    await first.refresh("alice@example.com")
    first.recordLogin(email: "alice@example.com")

    let second = Dashboard(data: data, fetcher: fetcher)
    try second.load()

    #expect(second.accounts == first.accounts)
    #expect(second.snapshots == first.snapshots)
    #expect(second.current == first.current)
}

@MainActor
@Test func removingAccountDropsItsSnapshot() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com")])
    let dashboard = makeDashboard(fetcher, data: data, emails: ["alice@example.com"])
    await dashboard.refresh("alice@example.com")

    dashboard.removeAccount(email: "alice@example.com")

    #expect(dashboard.accounts.accounts.isEmpty)
    #expect(dashboard.snapshots.latest(for: "alice@example.com") == nil)
    #expect(try data.accounts.load() == AccountList())
}
