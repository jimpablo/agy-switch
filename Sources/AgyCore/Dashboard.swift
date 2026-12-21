import Foundation
import Observation

// 看板的"大脑"（视图模型）：管理账号表和快照，决定能不能刷新，记录每一行的状态。
// SwiftUI 界面只负责把它显示出来。放在 AgyCore 里，所有规则都能用 swift test 测试。
//
// 刷新规则（DESIGN §4 频率保护）：
// - 同一时间只查一个号；
// - 当前登录的号用本地 agy 查（DESIGN §3），其他号用网页查；
// - 同一个号重复点：网页 1 分钟内、本地 agy 10 秒内，直接用上次的结果；
// - 刷新全部：按看板上的顺序（用户可以拖动调整）逐个查，两次查询之间随机等 3–5 秒，绝不并行（理由见 DESIGN §4.4）；
// - 刷新和切换账号互斥：查额度的流程按"新出现的标签页"认自己的标签页，
//   切换时用户正在 Chrome 里登录，两件事同时做可能认错、甚至关掉登录用的标签页。

/// 查一个账号额度的接口。真实实现是网页查询（WebQuotaProbe）；测试时用假的。
public protocol QuotaFetching: Sendable {
    func fetch(email: String) async throws -> WebQuotaResult
}

extension WebQuotaProbe: QuotaFetching {}

/// 每一行（每个账号）现在的状态。
public enum RowStatus: Equatable, Sendable {
    case idle
    /// 在"刷新全部"里排队
    case waiting
    case refreshing
    /// 查询失败；保留上一次的结果，并显示原因
    case failed(String)
    /// 额度已更新，但没能确认关掉打开的标签页，请用户手动关
    case tabLeftOpen
}

/// 点一次刷新的结果。
public enum RefreshOutcome: Equatable, Sendable {
    case fetched
    /// 1 分钟内刚查过，直接用上次的结果
    case recent
    /// 正在查别的号（同一时间只查一个）
    case busy
    case failed
}

/// "刷新全部"的进度。
public struct RefreshProgress: Equatable, Sendable {
    public let done: Int
    public let total: Int
}

/// "刷新全部"两次查询之间的等待：下一个要查的号，和开始查它的时刻。界面在这个号上显示倒计时。
public struct PendingQuery: Equatable, Sendable {
    public let email: String
    public let startsAt: Date
}

/// 时间、等待、间隔都可以替换：测试里时间固定、不真的等。
public struct DashboardEnvironment: Sendable {
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (Duration) async throws -> Void
    /// 刷新全部时，两次查询之间的间隔
    public var spacing: @Sendable () -> Duration

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        spacing: @escaping @Sendable () -> Duration = { .milliseconds(Int.random(in: 3_000...5_000)) }
    ) {
        self.now = now
        self.sleep = sleep
        self.spacing = spacing
    }
}

/// @MainActor：所有状态只在主线程上读写，界面可以直接显示，不会有并发冲突。
/// @Observable：状态一变，用到它的 SwiftUI 界面自动刷新。
@MainActor
@Observable
public final class Dashboard {
    /// 同一个号多久之内不重复查（网页）
    public static let cooldown: TimeInterval = 60
    /// 本地 agy 多久之内不重复查：只为防止连点（DESIGN §4）
    public static let agyCooldown: TimeInterval = 10
    /// 回到 App 时，多久之内不重复确认当前账号（DESIGN §8.3）
    public static let currentRecheckInterval: TimeInterval = 30

    public private(set) var accounts = AccountList()
    public private(set) var snapshots = SnapshotList()
    public private(set) var refreshAllProgress: RefreshProgress?
    /// 刷新全部时，正在等间隔的下一个号；不在等待时为 nil
    public private(set) var pendingQuery: PendingQuery?
    /// 正在刷新（单个或全部）。此时其他刷新按钮和切换按钮应该禁用
    public private(set) var isRefreshing = false
    /// 正在切换账号。此时刷新按钮应该禁用
    public private(set) var isSwitching = false
    /// 当前登录的账号；还没确认过时为 nil
    public private(set) var current: CurrentAccount?
    /// 是否已检测到本地 agy（没有安装 agy 时无法确认当前登录）
    public var canCheckCurrentAccount: Bool { agy != nil }

    /// 正在确认 agy 当前登录的是谁（约 1 秒）。此时刷新和切换都要等
    public private(set) var isCheckingCurrent = false
    /// 没能确认 agy 当前登录的是谁时的提示
    public private(set) var currentCheckError: String?
    /// 启动和回到 App 时是否自动确认当前账号（DESIGN §8.3）。
    /// 关闭后不会在切回前台时启动 agy，改为由用户点击「确认当前账号」时再确认。
    public var autoCheckCurrentAccount: Bool
    /// 存盘失败时的提示
    public private(set) var storageError: String?
    private var statuses: [String: RowStatus] = [:]

    // @ObservationIgnored：这些变化不需要让界面刷新
    @ObservationIgnored private let data: AppData
    @ObservationIgnored private let fetcher: any QuotaFetching
    /// 本地 agy；找不到 agy 时为 nil，所有号都用网页查
    @ObservationIgnored private let agy: (any AgyStatusReading)?
    @ObservationIgnored private let environment: DashboardEnvironment
    @ObservationIgnored private var cancelRequested = false
    /// 上次向 agy 确认当前账号的时间（包括刷新当前号时顺带确认的）
    @ObservationIgnored private var lastCurrentCheck: Date?
    /// 在等这次"确认当前账号"做完的调用方（切换账号）
    @ObservationIgnored private var currentCheckWaiters: [CheckedContinuation<Void, Never>] = []

    public init(data: AppData, fetcher: any QuotaFetching, agy: (any AgyStatusReading)? = nil,
                environment: DashboardEnvironment = DashboardEnvironment(),
                autoCheckCurrentAccount: Bool = true) {
        self.data = data
        self.fetcher = fetcher
        self.agy = agy
        self.environment = environment
        self.autoCheckCurrentAccount = autoCheckCurrentAccount
    }

    /// 用真实的数据文件夹、网页查询和本地 agy。
    public static func live() throws -> Dashboard {
        Dashboard(data: try AppData.standard(), fetcher: try WebQuotaProbe.live(), agy: try? AgyStatusProbe.live())
    }

    /// 读取存盘的账号表和快照。文件损坏时抛出错误（不当成空表，免得之后的保存把它覆盖掉）。
    public func load() throws {
        accounts = try data.accounts.load() ?? AccountList()
        snapshots = try data.snapshots.load() ?? SnapshotList()
        current = try data.current.load()
        // 旧版本可能记下了不在看板里的号
        if let email = current?.email, accounts.account(for: email) == nil {
            current = nil
        }
    }

    public func status(of email: String) -> RowStatus {
        statuses[AccountList.normalize(email)] ?? .idle
    }

    /// 这个号是不是当前登录的号
    public func isCurrent(_ email: String) -> Bool {
        current?.email == AccountList.normalize(email)
    }

    // MARK: - 当前账号

    /// 确认 agy 现在登录的是谁（App 启动时调用）。只看邮箱，不查额度：不算"自动刷新"（DESIGN §8.3）。
    /// 用户可能在本工具之外登录过别的号（比如在 Antigravity.app 里），所以不能只信 current.json。
    public func checkCurrentAccount() async {
        guard let agy, !isRefreshing, !isSwitching else { return }
        lastCurrentCheck = environment.now()
        isRefreshing = true
        isCheckingCurrent = true
        defer {
            isRefreshing = false
            isCheckingCurrent = false
            let waiters = currentCheckWaiters
            currentCheckWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        do {
            setCurrent(try await agy.readCurrentEmail())
            currentCheckError = nil
        } catch AgyStatusError.notLoggedIn {
            // 确认出来就是没登录（比如在 Antigravity.app 里退出了，两者共用一份登录）：
            // 这是确定的答案，不是"确认失败"，看板上不再有号标成"已登录"（DESIGN §8.3）。
            // 网络、代理报错是 .failed / .authenticationStalled，走下面保留原记录。
            setLoggedOut()
            currentCheckError = nil
        } catch {
            currentCheckError = "没能确认 agy 当前登录的账号：\(QuotaDisplay.message(for: error))"
        }
    }

    /// 关掉底部的"没能确认当前账号"提示条。
    public func dismissCurrentCheckError() {
        currentCheckError = nil
    }

    /// 等正在进行的"确认当前账号"做完；没有在确认时马上返回。
    /// 切换账号用：App 不在前台时，点"开始登录"这一下会先把 App 切到前台、触发确认（recheckCurrentAccount），
    /// 这不是用户在刷新，不该让切换失败（2026-12-05 实测，DESIGN §8.1）。
    public func waitForCurrentCheck() async {
        guard isCheckingCurrent else { return }
        await withCheckedContinuation { currentCheckWaiters.append($0) }
    }

    /// 回到 App 时再确认一次：用户可能刚在终端或 Antigravity.app 里换了号。
    /// 关闭 autoCheckCurrentAccount 后跳过（改由用户手动点"确认当前账号"）；
    /// 开启时 30 秒内确认过也不重复启动 agy，免得来回切换窗口时反复启动。
    public func recheckCurrentAccount() async {
        guard autoCheckCurrentAccount else { return }
        if let last = lastCurrentCheck,
           environment.now().timeIntervalSince(last) < Self.currentRecheckInterval {
            return
        }
        await checkCurrentAccount()
    }

    /// 等查额度时启动的 agy 全部退出。查完就显示结果，agy 在后台退出（约 4 秒）；
    /// 切换账号前要等它退完，否则会被当成"agy 命令行在运行"，两个 agy 也不该同时在跑。
    public func waitForAgyToExit() async {
        await agy?.waitUntilStopped()
    }

    /// App 退出前调用：结束本工具启动的 agy（包括还在查的），等它们正常退出。
    /// 不等的话，App 一退出 agy 就没人管了，会一直开着，下次切换时被当成"agy 命令行在运行"（DESIGN §4.3）。
    public func stopAgy() async {
        await agy?.stopAll()
    }

    /// 记下 agy 现在登录的号；和原来一样就不动（保留原来的时间）。
    /// 不在看板里的号多半是用户故意不加的：不添加、不提示，也不记下它的邮箱，
    /// 只是看板上没有号再标成"已登录"（DESIGN §8.3）。
    private func setCurrent(_ email: String) {
        let email = AccountList.normalize(email)
        lastCurrentCheck = environment.now()
        guard accounts.account(for: email) != nil else {
            if current != nil {
                current = nil
                save()
            }
            return
        }
        guard current?.email != email else { return }
        current = CurrentAccount(email: email, since: environment.now())
        save()
    }

    /// agy 确认没有登录：清掉当前账号和 current.json。
    private func setLoggedOut() {
        lastCurrentCheck = environment.now()
        guard current != nil else { return }
        current = nil
        save()
    }

    // MARK: - 刷新

    @discardableResult
    public func refresh(_ email: String) async -> RefreshOutcome {
        guard !isRefreshing, !isSwitching else { return .busy }
        isRefreshing = true
        defer { isRefreshing = false }
        return await refreshOne(email)
    }

    /// 刷新全部：按看板上的顺序逐个查。
    public func refreshAll() async {
        guard !isRefreshing, !isSwitching else { return }
        isRefreshing = true
        cancelRequested = false
        let emails = accounts.accounts.map(\.email)
        defer {
            isRefreshing = false
            refreshAllProgress = nil
            pendingQuery = nil
            // 取消后，还在排队的恢复成普通状态
            for email in emails where statuses[email] == .waiting {
                statuses[email] = .idle
            }
        }

        for email in emails {
            statuses[email] = .waiting
        }
        refreshAllProgress = RefreshProgress(done: 0, total: emails.count)

        var queriedBefore = false
        for (index, email) in emails.enumerated() {
            if cancelRequested { break }
            if !isRecent(email) {
                // 只在两次真正的查询之间等待：跳过的号不需要间隔
                if queriedBefore {
                    let spacing = environment.spacing()
                    pendingQuery = PendingQuery(email: email,
                                                startsAt: environment.now().addingTimeInterval(Self.seconds(spacing)))
                    try? await environment.sleep(spacing)
                    pendingQuery = nil
                    if cancelRequested { break }
                }
                await refreshOne(email)
                queriedBefore = true
            } else {
                statuses[email] = .idle
            }
            refreshAllProgress = RefreshProgress(done: index + 1, total: emails.count)
        }
    }

    /// Duration 换算成秒（Date 的加减用秒）
    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }

    /// 取消刷新全部：查完当前这个号就停下。
    public func cancelRefreshAll() {
        cancelRequested = true
    }

    @discardableResult
    private func refreshOne(_ email: String) async -> RefreshOutcome {
        let email = AccountList.normalize(email)
        guard accounts.account(for: email) != nil else { return .failed }
        if isRecent(email) {
            statuses[email] = .idle
            return .recent
        }

        statuses[email] = .refreshing
        if let agy, isCurrent(email) {
            do {
                let status = try await agy.read(includeQuota: true)
                // 邮箱和额度在同一份数据里：额度记到 agy 实际登录的号上
                setCurrent(status.email)
                if let snapshot = status.snapshot, accounts.account(for: snapshot.email) != nil {
                    snapshots.record(snapshot)
                    save()
                }
                if current?.email == email {
                    statuses[email] = .idle
                    return .fetched
                }
                // agy 登录的已经不是这个号（在别处换过号）：这个号改用网页查，按网页的 1 分钟规则
                if isRecent(email) {
                    statuses[email] = .idle
                    return .recent
                }
            } catch AgyStatusError.notLoggedIn {
                // agy 已确认没登录（在别处退出了）：这个号不再是当前账号，同样改用网页查
                setLoggedOut()
                if isRecent(email) {
                    statuses[email] = .idle
                    return .recent
                }
            } catch {
                statuses[email] = .failed(QuotaDisplay.message(for: error))
                return .failed
            }
        }
        do {
            let result = try await fetcher.fetch(email: email)
            snapshots.record(result.snapshot)
            accounts.fillTier(from: result.snapshot)
            save()
            statuses[email] = result.closedOwnTab ? .idle : .tabLeftOpen
            return .fetched
        } catch {
            statuses[email] = .failed(QuotaDisplay.message(for: error))
            return .failed
        }
    }

    /// 刚查过：当前登录的号（用本地 agy 查）看 10 秒，其他号（用网页查）看 1 分钟。
    private func isRecent(_ email: String) -> Bool {
        guard let last = snapshots.latest(for: email) else { return false }
        let cooldown = agy != nil && isCurrent(email) ? Self.agyCooldown : Self.cooldown
        return environment.now().timeIntervalSince(last.fetchedAt) < cooldown
    }

    // MARK: - 切换账号

    /// 开始切换。正在刷新、或者已经有一个切换在进行时，返回 false。
    /// 拿到之后必须调用 endSwitch() 交还。
    public func beginSwitch() -> Bool {
        guard !isRefreshing, !isSwitching else { return false }
        isSwitching = true
        return true
    }

    public func endSwitch() {
        isSwitching = false
    }

    /// 登录成功（agy 输出了 `Signed in as <邮箱>.`）：记为当前账号。
    /// 账号表里没有这个邮箱时加进去（DESIGN §8.1 第 7 步：添加账号 = 第一次登录这个号）。
    public func recordLogin(email: String) {
        let email = AccountList.normalize(email)
        accounts.add(email: email)
        current = CurrentAccount(email: email, since: environment.now())
        lastCurrentCheck = environment.now()
        currentCheckError = nil
        save()
    }

    /// 退出登录成功（`agy logout`）：清除本机记录的当前账号与 current.json（DESIGN §8.4）。
    public func clearCurrentAccount() {
        current = nil
        lastCurrentCheck = environment.now()
        currentCheckError = nil
        save()
    }

    // MARK: - 账号

    /// 手动添加账号：只加进看板，不改变 agy 当前登录的号（登录添加见 recordLogin）。
    public func addAccount(email: String) {
        if accounts.add(email: email) {
            save()
        }
    }

    /// 调整账号的顺序（看板上拖动）。刷新全部也按这个顺序查。
    /// 刷新全部进行中也可以拖：它开始时已经记下了要查的号和顺序，不受影响。
    public func moveAccounts(fromOffsets source: IndexSet, toOffset destination: Int) {
        accounts.move(fromOffsets: source, toOffset: destination)
        save()
    }

    public func removeAccount(email: String) {
        accounts.remove(email: email)
        snapshots.remove(email: email)
        statuses[AccountList.normalize(email)] = nil
        // 删掉的是当前登录的号：和"登录的号不在看板里"一样，不再记着它
        if isCurrent(email) {
            current = nil
        }
        save()
    }

    public func setTier(_ tier: Tier?, for email: String) {
        accounts.setTier(tier, for: email)
        save()
    }

    private func save() {
        do {
            try data.accounts.save(accounts)
            try data.snapshots.save(snapshots)
            if let current {
                try data.current.save(current)
            } else {
                try data.current.remove()
            }
            storageError = nil
        } catch {
            storageError = "保存失败：\(error.localizedDescription)"
        }
    }
}
