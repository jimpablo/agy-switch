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

/// 等间隔的时候，看一眼看板上"下一个是谁、什么时候开始"。
@MainActor
private final class PendingRecorder {
    weak var dashboard: Dashboard?
    private(set) var seen: [PendingQuery?] = []
    func record() { seen.append(dashboard?.pendingQuery) }
}

/// 两次查询之间等待时，记下下一个号和开始时刻（界面显示倒计时）；等完就清掉。
@MainActor
@Test func refreshAllShowsWhoIsNextDuringSpacing() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let emails = ["a@example.com", "b@example.com"]
    let fetcher = FakeFetcher(Dictionary(uniqueKeysWithValues: emails.map { ($0, fetched($0)) }))
    let recorder = PendingRecorder()
    let dashboard = Dashboard(data: data, fetcher: fetcher, environment: DashboardEnvironment(
        now: { now }, sleep: { _ in await recorder.record() }, spacing: { .milliseconds(3_500) }))
    recorder.dashboard = dashboard
    for email in emails { dashboard.addAccount(email: email) }

    await dashboard.refreshAll()

    #expect(recorder.seen == [PendingQuery(email: "b@example.com", startsAt: now.addingTimeInterval(3.5))])
    #expect(dashboard.pendingQuery == nil)
}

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

// MARK: - 当前登录的号：用本地 agy

/// 假的本地 agy：按顺序返回事先准备好的结果，记下每次是否要额度。
private actor FakeAgy: AgyStatusReading {
    private(set) var calls: [Bool] = []
    private var results: [Result<AgyStatus, AgyStatusError>]

    init(_ results: [Result<AgyStatus, AgyStatusError>]) {
        self.results = results
    }

    func read(includeQuota: Bool) async throws -> AgyStatus {
        calls.append(includeQuota)
        return try (results.isEmpty ? .failure(.timedOut) : results.removeFirst()).get()
    }
}

private func agyStatus(_ email: String, at date: Date = now, quota: Bool = true) -> Result<AgyStatus, AgyStatusError> {
    .success(AgyStatus(email: email, snapshot: quota ? QuotaSnapshot(
        email: email, fetchedAt: date, source: .agyCLI, plan: nil, groups: []) : nil))
}

@MainActor
private func makeDashboard(_ fetcher: FakeFetcher, agy: FakeAgy, data: AppData, emails: [String],
                           clock: @escaping @Sendable () -> Date = { now }) -> Dashboard {
    let dashboard = Dashboard(data: data, fetcher: fetcher, agy: agy, environment: DashboardEnvironment(
        now: clock, sleep: { _ in }, spacing: { .seconds(4) }))
    for email in emails { dashboard.addAccount(email: email) }
    return dashboard
}

/// 启动时确认登录的是谁：只要邮箱，不查额度、不记快照。
@MainActor
@Test func checkCurrentAccountMarksLoggedInAccount() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let agy = FakeAgy([agyStatus("bob@example.com", quota: false)])
    let dashboard = makeDashboard(FakeFetcher([:]), agy: agy, data: data,
                                  emails: ["alice@example.com", "bob@example.com"])

    await dashboard.checkCurrentAccount()

    #expect(await agy.calls == [false])
    #expect(dashboard.isCurrent("bob@example.com"))
    #expect(try data.current.load() == CurrentAccount(email: "bob@example.com", since: now))
    #expect(dashboard.snapshots.latest(for: "bob@example.com") == nil)
    #expect(dashboard.currentCheckError == nil)
    #expect(!dashboard.isCheckingCurrent && !dashboard.isRefreshing)
}

/// 确认出 agy 没登录（比如在 Antigravity.app 里退出了）：这是确定的答案，
/// 看板上不再有号标成"已登录"，current.json 删除，也不当成"确认失败"提示。
@MainActor
@Test func loggedOutCheckClearsCurrentAccount() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = makeDashboard(FakeFetcher([:]), agy: FakeAgy([.failure(.notLoggedIn)]), data: data,
                                  emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    await dashboard.checkCurrentAccount()

    #expect(dashboard.current == nil)
    #expect(!dashboard.isCurrent("alice@example.com"))
    #expect(try data.current.load() == nil)
    #expect(dashboard.currentCheckError == nil)
    #expect(dashboard.accounts.accounts.map(\.email) == ["alice@example.com"])
}

/// 确认不了（比如超时）：原来的记录不动，显示原因。
@MainActor
@Test func failedCheckKeepsCurrentAccount() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = makeDashboard(FakeFetcher([:]), agy: FakeAgy([.failure(.timedOut)]), data: data,
                                  emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    await dashboard.checkCurrentAccount()

    #expect(dashboard.isCurrent("alice@example.com"))
    #expect(try data.current.load()?.email == "alice@example.com")
    #expect(dashboard.currentCheckError?.hasPrefix("没能确认 agy 当前登录的账号：") == true)
}

/// 确认时遇到校验/网络报错：原来的记录不动，显示 agy 的真实报错，不误报成"没有登录"。
@MainActor
@Test func failedCheckShowsVerificationErrorWithoutClaimingLoggedOut() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let reason = #"could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF"#
    let dashboard = makeDashboard(FakeFetcher([:]), agy: FakeAgy([.failure(.failed(reason))]), data: data,
                                  emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    await dashboard.checkCurrentAccount()

    #expect(dashboard.isCurrent("alice@example.com"))
    #expect(dashboard.currentCheckError == "没能确认 agy 当前登录的账号：agy 报错：\(reason)")
}

/// 回到 App 时再确认：30 秒内确认过就不启动 agy，过了就再确认，发现在别处换过号。
@MainActor
@Test func recheckCurrentAccountWaitsThirtySeconds() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let clock = Clock(now)
    let agy = FakeAgy([agyStatus("alice@example.com", quota: false), agyStatus("bob@example.com", quota: false)])
    let dashboard = makeDashboard(FakeFetcher([:]), agy: agy, data: data,
                                  emails: ["alice@example.com", "bob@example.com"], clock: { clock.now })
    await dashboard.checkCurrentAccount()

    clock.now = now.addingTimeInterval(20)
    await dashboard.recheckCurrentAccount()
    #expect(await agy.calls == [false])
    #expect(dashboard.isCurrent("alice@example.com"))

    clock.now = now.addingTimeInterval(40)
    await dashboard.recheckCurrentAccount()
    #expect(await agy.calls == [false, false])
    #expect(dashboard.isCurrent("bob@example.com"))
    #expect(!dashboard.isCurrent("alice@example.com"))
}

/// 确认失败也算确认过：agy 没登录时，来回切换窗口不会反复启动 agy。
@MainActor
@Test func recheckAfterFailedCheckAlsoWaits() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let clock = Clock(now)
    let agy = FakeAgy([.failure(.notLoggedIn)])
    let dashboard = makeDashboard(FakeFetcher([:]), agy: agy, data: data, emails: ["alice@example.com"],
                                  clock: { clock.now })
    await dashboard.checkCurrentAccount()

    clock.now = now.addingTimeInterval(10)
    await dashboard.recheckCurrentAccount()
    #expect(await agy.calls == [false])
}

/// agy 登录的号不在看板里（用户故意不加的）：不添加、不记下它的邮箱，原来标成"当前"的号也不再是当前。
@MainActor
@Test func accountOffBoardIsNotRecorded() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let agy = FakeAgy([agyStatus("carol@example.com", quota: false)])
    let dashboard = makeDashboard(FakeFetcher([:]), agy: agy, data: data, emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    await dashboard.checkCurrentAccount()

    #expect(dashboard.current == nil)
    #expect(!dashboard.isCurrent("alice@example.com"))
    #expect(dashboard.accounts.accounts.map(\.email) == ["alice@example.com"])
    #expect(try data.current.load() == nil)
    #expect(dashboard.currentCheckError == nil)
}

/// 刷新时才发现登录的号不在看板里：额度不记，点的这个号改用网页查。
@MainActor
@Test func refreshWithOffBoardLoginFallsBackToWeb() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com")])
    let agy = FakeAgy([agyStatus("carol@example.com")])
    let dashboard = makeDashboard(fetcher, agy: agy, data: data, emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    #expect(await dashboard.refresh("alice@example.com") == .fetched)

    #expect(dashboard.current == nil)
    #expect(await fetcher.calls == ["alice@example.com"])
    #expect(dashboard.snapshots.latest(for: "carol@example.com") == nil)
    #expect(try data.current.load() == nil)
}

/// 删掉当前登录的号：也不再记着它。
@MainActor
@Test func removingCurrentAccountForgetsIt() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = makeDashboard(FakeFetcher([:]), data: data, emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    dashboard.removeAccount(email: "alice@example.com")

    #expect(dashboard.current == nil)
    #expect(try data.current.load() == nil)
}

/// 旧版本记下的、不在看板里的号，读进来时就忽略。
@MainActor
@Test func loadIgnoresCurrentAccountOffBoard() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    try data.accounts.save(AccountList([Account(email: "alice@example.com")]))
    try data.current.save(CurrentAccount(email: "carol@example.com", since: now))
    let dashboard = Dashboard(data: data, fetcher: FakeFetcher([:]))

    try dashboard.load()

    #expect(dashboard.current == nil)
}

/// 当前登录的号用本地 agy 查，不开网页。
@MainActor
@Test func refreshCurrentAccountUsesAgy() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher([:])
    let agy = FakeAgy([agyStatus("alice@example.com")])
    let dashboard = makeDashboard(fetcher, agy: agy, data: data, emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    #expect(await dashboard.refresh("alice@example.com") == .fetched)

    #expect(await agy.calls == [true])
    #expect(await fetcher.calls.isEmpty)
    #expect(dashboard.snapshots.latest(for: "alice@example.com")?.source == .agyCLI)
    #expect(dashboard.status(of: "alice@example.com") == .idle)
}

/// agy 实际登录的是别的号（在别处换过号）：额度记到那个号上、改正"当前"，点的这个号改用网页查。
@MainActor
@Test func refreshFollowsAccountAgyIsLoggedInto() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com")])
    let agy = FakeAgy([agyStatus("bob@example.com")])
    let dashboard = makeDashboard(fetcher, agy: agy, data: data, emails: ["alice@example.com", "bob@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    #expect(await dashboard.refresh("alice@example.com") == .fetched)

    #expect(dashboard.isCurrent("bob@example.com"))
    #expect(dashboard.snapshots.latest(for: "bob@example.com")?.source == .agyCLI)
    #expect(await fetcher.calls == ["alice@example.com"])
    #expect(dashboard.snapshots.latest(for: "alice@example.com")?.source == .web)
}

/// 刷新当前号时 agy 已确认没登录（在别处退出了）：不再标为当前，点的这个号改用网页查。
@MainActor
@Test func refreshAfterLogoutElsewhereFallsBackToWeb() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher(["alice@example.com": fetched("alice@example.com")])
    let agy = FakeAgy([.failure(.notLoggedIn)])
    let dashboard = makeDashboard(fetcher, agy: agy, data: data, emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    #expect(await dashboard.refresh("alice@example.com") == .fetched)

    #expect(dashboard.current == nil)
    #expect(try data.current.load() == nil)
    #expect(await agy.calls == [true])
    #expect(await fetcher.calls == ["alice@example.com"])
    #expect(dashboard.snapshots.latest(for: "alice@example.com")?.source == .web)
    #expect(dashboard.status(of: "alice@example.com") == .idle)
}

/// 刷新当前号时 agy 报错（网络、代理）：不能断定退出了，仍是当前号，显示原因，不改用网页。
@MainActor
@Test func refreshAgyErrorKeepsCurrentAccount() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let fetcher = FakeFetcher([:])
    let agy = FakeAgy([.failure(.authenticationStalled)])
    let dashboard = makeDashboard(fetcher, agy: agy, data: data, emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")

    #expect(await dashboard.refresh("alice@example.com") == .failed)

    #expect(dashboard.isCurrent("alice@example.com"))
    #expect(await fetcher.calls.isEmpty)
}

/// 本地 agy 只防连点：10 秒内不重复查，过了 10 秒（哪怕不到 1 分钟）就再查。
@MainActor
@Test func agyCooldownIsTenSeconds() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let clock = Clock(now)
    let agy = FakeAgy([agyStatus("alice@example.com"), agyStatus("alice@example.com")])
    let dashboard = makeDashboard(FakeFetcher([:]), agy: agy, data: data, emails: ["alice@example.com"],
                                  clock: { clock.now })
    dashboard.recordLogin(email: "alice@example.com")
    await dashboard.refresh("alice@example.com")

    clock.now = now.addingTimeInterval(5)
    #expect(await dashboard.refresh("alice@example.com") == .recent)
    clock.now = now.addingTimeInterval(15)
    #expect(await dashboard.refresh("alice@example.com") == .fetched)
    #expect(await agy.calls == [true, true])
}

/// 可以在测试里拨动的时钟。
private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// 调整顺序会存盘，刷新全部按新的顺序查。
@MainActor
@Test func reorderedAccountsAreSavedAndRefreshedInOrder() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let emails = ["a@example.com", "b@example.com", "c@example.com"]
    let fetcher = FakeFetcher(Dictionary(uniqueKeysWithValues: emails.map { ($0, fetched($0)) }))
    let dashboard = makeDashboard(fetcher, data: data, emails: emails)

    dashboard.moveAccounts(fromOffsets: IndexSet([2]), toOffset: 0)   // c 拖到最前面
    await dashboard.refreshAll()

    #expect(await fetcher.calls == ["c@example.com", "a@example.com", "b@example.com"])
    let reloaded = Dashboard(data: data, fetcher: fetcher)
    try reloaded.load()
    #expect(reloaded.accounts.accounts.map(\.email) == ["c@example.com", "a@example.com", "b@example.com"])
}

/// 关闭"自动确认当前账号"后，切回前台（recheckCurrentAccount）不会启动 agy；手动点 checkCurrentAccount 仍会立刻确认。
@MainActor
@Test func recheckSkipsWhenAutoCheckIsDisabled() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let clock = Clock(now)
    let agy = FakeAgy([agyStatus("bob@example.com", quota: false)])
    let dashboard = makeDashboard(FakeFetcher([:]), agy: agy, data: data,
                                  emails: ["alice@example.com", "bob@example.com"], clock: { clock.now })
    dashboard.autoCheckCurrentAccount = false

    await dashboard.recheckCurrentAccount()
    clock.now = now.addingTimeInterval(60)
    await dashboard.recheckCurrentAccount()
    #expect(await agy.calls.isEmpty)
    #expect(dashboard.current == nil)

    await dashboard.checkCurrentAccount()
    #expect(await agy.calls == [false])
    #expect(dashboard.isCurrent("bob@example.com"))
}

/// 退出当前登录后清除内存记录、current.json 与错误提示条。
@MainActor
@Test func clearCurrentAccountRemovesSavedCurrent() async throws {
    let data = temporaryData()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let agy = FakeAgy([.failure(.timedOut)])
    let dashboard = makeDashboard(FakeFetcher([:]), agy: agy, data: data, emails: ["alice@example.com"])
    dashboard.recordLogin(email: "alice@example.com")
    await dashboard.checkCurrentAccount()
    #expect(dashboard.currentCheckError != nil)

    dashboard.clearCurrentAccount()

    #expect(dashboard.current == nil)
    #expect(!dashboard.isCurrent("alice@example.com"))
    #expect(dashboard.currentCheckError == nil)
    #expect(try data.current.load() == nil)
}
