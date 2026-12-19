import Foundation
import Testing
@testable import AgyCore

// 切换账号流程的测试（DESIGN §8.1）：检查冲突的程序 → 启动登录 → 提交授权码 → 记为当前账号。

private let now = Date(timeIntervalSince1970: 1_796_000_000)
private let loginURL = URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=test")!

/// 假的登录进程：submit 返回事先定好的结果，并记下发生了什么。
private actor FakeSession: LoginSession {
    nonisolated let url = loginURL
    private let result: Result<String, any Error>
    private(set) var submitCount = 0
    private(set) var cancelled = false

    init(_ result: Result<String, LoginError>) {
        self.result = result.mapError { $0 as any Error }
    }

    init(error: any Error) {
        self.result = .failure(error)
    }

    func submit(code: String) async throws -> String {
        submitCount += 1
        return try result.get()
    }

    func cancel() async {
        cancelled = true
    }
}

/// 假的外部环境：哪些程序在运行、启动了几次登录、在哪个 profile 打开了什么。
private actor FakeWorld {
    var running: [String] = []
    private(set) var loginsStarted = 0
    private(set) var opened: [String] = []
    /// 发生过的事，按顺序
    private(set) var events: [String] = []

    func setRunning(_ names: [String]) { running = names }
    func startLogin() {
        loginsStarted += 1
        events.append("startLogin")
    }
    func open(_ url: URL, _ email: String) {
        opened.append("\(email) \(url.absoluteString)")
        events.append("open")
    }
    func record(_ event: String) { events.append(event) }
}

@MainActor
private func makeSwitch(to target: String?, session: FakeSession, world: FakeWorld,
                        dashboard: Dashboard) -> AccountSwitch {
    AccountSwitch(target: target, dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: { await world.running },
        startLogin: {
            await world.startLogin()
            return session
        },
        openInChrome: { url, email in await world.open(url, email) }))
}

@MainActor
private func makeDashboard() -> (Dashboard, AppData) {
    let data = AppData(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgySwitchTests-\(UUID().uuidString)"))
    let dashboard = Dashboard(data: data, fetcher: NoFetcher(),
                              environment: DashboardEnvironment(now: { now }))
    dashboard.addAccount(email: "alice@example.com")
    dashboard.addAccount(email: "bob@example.com")
    return (dashboard, data)
}

private struct NoFetcher: QuotaFetching {
    func fetch(email: String) async throws -> WebQuotaResult { throw WebQuotaError.tabNotFound }
}

// MARK: - 测试

@MainActor
@Test func switchLogsInAndMarksCurrent() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let session = FakeSession(.success("bob@example.com"))
    let world = FakeWorld()
    let flow = makeSwitch(to: "bob@example.com", session: session, world: world, dashboard: dashboard)

    await flow.start()
    #expect(flow.step == .waitingForCode(loginURL))
    #expect(dashboard.isSwitching)   // 切换期间不能刷新
    // 开始后自动在目标账号的 profile 里打开
    #expect(await world.opened == ["bob@example.com \(loginURL.absoluteString)"])

    await flow.openInChrome()   // "重新打开"
    #expect(await world.opened.count == 2)

    await flow.submit(code: "code")
    #expect(flow.step == .succeeded(email: "bob@example.com"))
    #expect(!flow.loggedInOtherAccount)
    #expect(dashboard.isCurrent("bob@example.com"))
    #expect(!dashboard.isSwitching)
}

/// 用户在浏览器里选了别的号：以 agy 说的为准，并提示"登录的不是目标账号"。
@MainActor
@Test func loggingInAnotherAccountIsFlagged() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let flow = makeSwitch(to: "bob@example.com", session: FakeSession(.success("alice@example.com")),
                          world: FakeWorld(), dashboard: dashboard)

    await flow.start()
    await flow.submit(code: "code")

    #expect(flow.loggedInOtherAccount)
    #expect(dashboard.isCurrent("alice@example.com"))
}

/// 授权码错误：原来的当前账号不变，可以重试（重试会重新启动登录，拿到新链接）。
@MainActor
@Test func failedLoginKeepsCurrentAccount() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    dashboard.recordLogin(email: "alice@example.com")
    let world = FakeWorld()
    let flow = makeSwitch(to: "bob@example.com", session: FakeSession(.failure(.failed("token exchange failed"))),
                          world: world, dashboard: dashboard)

    await flow.start()
    await flow.submit(code: "wrong")

    guard case .failed(let message) = flow.step else {
        Issue.record("应该是失败状态，实际是 \(flow.step)")
        return
    }
    #expect(message.contains("token exchange failed"))
    #expect(dashboard.isCurrent("alice@example.com"))
    #expect(!dashboard.isSwitching)

    await flow.start()   // 重试
    #expect(await world.loginsStarted == 2)
}

/// 登录成功但回查 `agy login --status` 报错时，直接展示 agy 报错，不误称"原来的登录保持不变"。
@MainActor
@Test func statusVerificationErrorAfterSubmitShowsAgyReasonWithoutClaimingOldLoginKept() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    dashboard.recordLogin(email: "alice@example.com")
    let reason = #"could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF"#
    let flow = makeSwitch(to: "bob@example.com", session: FakeSession(error: AgyStatusError.failed(reason)),
                          world: FakeWorld(), dashboard: dashboard)

    await flow.start()
    await flow.submit(code: "good")

    guard case .failed(let message) = flow.step else {
        Issue.record("应该是失败状态，实际是 \(flow.step)")
        return
    }
    #expect(message == "agy 报错：\(reason)")
    #expect(!message.contains("原来的登录保持不变"))
    #expect(!dashboard.isSwitching)
}

/// 切换时接下来会把 Chrome 切到前台：所以不自动开始，等用户点"开始登录"。取消后回到这一步。
@MainActor
@Test func waitsForUserToStart() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    let session = FakeSession(.success("carol@example.com"))
    let flow = makeSwitch(to: nil, session: session, world: world, dashboard: dashboard)

    #expect(flow.step == .ready)
    #expect(await world.loginsStarted == 0)
    #expect(!dashboard.isSwitching)

    await flow.start()
    #expect(flow.step == .waitingForCode(loginURL))
    await flow.cancel()
    #expect(flow.step == .ready)
    #expect(await session.cancelled)
    #expect(!dashboard.isSwitching)
}

/// Antigravity.app 或 agy 在运行：先请用户关掉，不启动登录。关掉后重新检测就能继续。
@MainActor
@Test func runningAppsBlockTheSwitch() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    await world.setRunning(["Antigravity"])
    let flow = makeSwitch(to: "bob@example.com", session: FakeSession(.success("bob@example.com")),
                          world: world, dashboard: dashboard)

    await flow.start()
    #expect(flow.step == .appsRunning(["Antigravity"]))
    #expect(await world.loginsStarted == 0)
    #expect(!dashboard.isSwitching)

    await world.setRunning([])
    await flow.start()
    #expect(flow.step == .waitingForCode(loginURL))
}

/// 用户开着的 agy 会话算冲突；agy 自己的后台更新程序不算（它跑一两分钟就退出，用户也找不到它）。
@Test func backgroundUpdaterIsNotARunningAgy() {
    // ps -axww -o ucomm=,args= 的格式：进程名补空格到 16 个字符，然后是命令行
    let updater = "agy              /Users/someone/.local/bin/agy --bg-updater --app_data_dir=antigravity-cli --gemini_dir=.gemini"
    let others = """
        launchd          /sbin/launchd
        Google Chrome He /Applications/Google Chrome.app/Contents/Frameworks/agy
        agyswitch        /usr/local/bin/agyswitch
        zsh              -zsh agy
        """
    #expect(!RunningAgy.hasUserAgy(inProcessList: others))
    #expect(!RunningAgy.hasUserAgy(inProcessList: others + "\n" + updater))

    for session in [
        "agy              agy",
        "agy              /Users/someone/.local/bin/agy --model fast",
        "agy              /Users/some one/bin/agy",
    ] {
        #expect(RunningAgy.hasUserAgy(inProcessList: [others, updater, session].joined(separator: "\n")))
    }
}

/// 正在刷新额度（或已经有一个切换）时不能开始。
@MainActor
@Test func busyDashboardBlocksTheSwitch() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    let flow = makeSwitch(to: "bob@example.com", session: FakeSession(.success("bob@example.com")),
                          world: world, dashboard: dashboard)
    #expect(dashboard.beginSwitch())

    await flow.start()

    #expect(flow.step == .busy)
    #expect(await world.loginsStarted == 0)
}

/// 本工具正在刷新（比如用 agy 查当前号）时，pgrep 也会找到这个 agy：应该提示"等刷新结束"，
/// 不能误报成"请先退出 agy 命令行"。
@MainActor
@Test func ownRefreshIsNotReportedAsRunningAgy() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    await world.setRunning(["agy 命令行"])
    let flow = makeSwitch(to: nil, session: FakeSession(.success("carol@example.com")),
                          world: world, dashboard: dashboard)
    #expect(dashboard.beginSwitch())   // 代表"本工具正在忙"

    await flow.start()

    #expect(flow.step == .busy)
}

/// 取消：交给登录进程取消，交还"切换中"的锁。
@MainActor
@Test func cancelEndsTheLogin() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let session = FakeSession(.success("bob@example.com"))
    let flow = makeSwitch(to: "bob@example.com", session: session, world: FakeWorld(), dashboard: dashboard)
    await flow.start()

    await flow.cancel()

    #expect(await session.cancelled)
    #expect(await session.submitCount == 0)
    #expect(!dashboard.isSwitching)
    #expect(dashboard.current == nil)
}

// MARK: - 添加账号（不指定目标，登录上哪个号就加哪个）

@MainActor
@Test func addingLogsInAndAddsNewAccount() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    let flow = makeSwitch(to: nil, session: FakeSession(.success("Carol@Example.com")), world: world,
                          dashboard: dashboard)
    #expect(flow.isAdding)

    await flow.start()
    await flow.openInChrome()   // 不知道是哪个 profile：什么也不做，只能复制链接
    #expect(await world.opened.isEmpty)

    await flow.submit(code: "code")
    #expect(flow.step == .succeeded(email: "Carol@Example.com"))
    #expect(flow.addedNewAccount)
    #expect(!flow.loggedInOtherAccount)   // 没有目标，不算"登录的不是目标账号"
    #expect(dashboard.accounts.accounts.map(\.email) == ["alice@example.com", "bob@example.com", "carol@example.com"])
    #expect(dashboard.isCurrent("carol@example.com"))
}

/// 登录的号已经在看板里：不重复添加，只是切换到它。
@MainActor
@Test func addingExistingAccountJustSwitches() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let flow = makeSwitch(to: nil, session: FakeSession(.success("bob@example.com")), world: FakeWorld(),
                          dashboard: dashboard)

    await flow.start()
    await flow.submit(code: "code")

    #expect(!flow.addedNewAccount)
    #expect(dashboard.accounts.accounts.count == 2)
    #expect(dashboard.isCurrent("bob@example.com"))
}

/// 假的本地 agy：总是报告登录的是 email，并给一份额度。
private struct FakeAgy: AgyStatusReading {
    let email: String
    func read(includeQuota: Bool) async throws -> AgyStatus {
        AgyStatus(email: email, snapshot: QuotaSnapshot(email: email, fetchedAt: now, source: .agyCLI,
                                                         plan: nil, groups: []))
    }
}

/// 本地 agy 刚查完额度、还在后台退出：记下"等它退完"发生的时刻。
private struct ExitingAgy: AgyStatusReading {
    let world: FakeWorld
    func read(includeQuota: Bool) async throws -> AgyStatus { throw AgyStatusError.timedOut }
    func waitUntilStopped() async { await world.record("agyExited") }
}

/// 切换前先等查额度的 agy 退完，再检查在运行的程序：否则正在退出的它会被当成"agy 命令行在运行"。
@MainActor
@Test func switchWaitsForQuotaAgyToExit() async throws {
    let world = FakeWorld()
    let data = AppData(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgySwitchTests-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = Dashboard(data: data, fetcher: NoFetcher(), agy: ExitingAgy(world: world),
                              environment: DashboardEnvironment(now: { now }))
    dashboard.addAccount(email: "bob@example.com")
    let session = FakeSession(.success("bob@example.com"))
    let flow = AccountSwitch(target: "bob@example.com", dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: {
            await world.record("runningApps")
            return []
        },
        startLogin: {
            await world.startLogin()
            return session
        },
        openInChrome: { url, email in await world.open(url, email) }))

    await flow.start()

    #expect(await world.events == ["agyExited", "runningApps", "startLogin", "open"])
    await flow.cancel()
}

/// 登录添加成功后，顺便用 agy CLI 查一次这个号的额度。
@MainActor
@Test func addingRefreshesNewAccountThroughAgy() async throws {
    let data = AppData(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgySwitchTests-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = Dashboard(data: data, fetcher: NoFetcher(), agy: FakeAgy(email: "carol@example.com"),
                              environment: DashboardEnvironment(now: { now }))
    let flow = makeSwitch(to: nil, session: FakeSession(.success("carol@example.com")), world: FakeWorld(),
                          dashboard: dashboard)

    await flow.start()
    await flow.submit(code: "code")

    #expect(dashboard.snapshots.latest(for: "carol@example.com")?.source == .agyCLI)
    #expect(flow.quotaOutcome == .fetched && !flow.isQueryingQuota)
    #expect(!dashboard.isRefreshing && !dashboard.isSwitching)
}

/// 切换（有目标账号）不在这里查额度。
@MainActor
@Test func switchingDoesNotRefresh() async throws {
    let data = AppData(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgySwitchTests-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = Dashboard(data: data, fetcher: NoFetcher(), agy: FakeAgy(email: "bob@example.com"),
                              environment: DashboardEnvironment(now: { now }))
    dashboard.addAccount(email: "bob@example.com")
    let flow = makeSwitch(to: "bob@example.com", session: FakeSession(.success("bob@example.com")),
                          world: FakeWorld(), dashboard: dashboard)

    await flow.start()
    await flow.submit(code: "code")

    #expect(dashboard.snapshots.latest(for: "bob@example.com") == nil)
    #expect(flow.quotaOutcome == nil)
}

/// 切换：agy 打印出链接后（它自己不打开浏览器），在目标账号的 profile 里打开。
@MainActor
@Test func switchOpensTheLinkInTheTargetProfile() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    let flow = makeSwitch(to: "bob@example.com", session: FakeSession(.success("bob@example.com")), world: world,
                          dashboard: dashboard)

    await flow.start()

    #expect(await world.events == ["startLogin", "open"])
    #expect(await world.opened == ["bob@example.com \(loginURL.absoluteString)"])
    #expect(flow.step == .waitingForCode(loginURL))
}

/// 添加账号：不知道是哪个号，什么也不打开，由用户复制链接。
@MainActor
@Test func addingOpensNothing() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    let flow = makeSwitch(to: nil, session: FakeSession(.success("carol@example.com")), world: world,
                          dashboard: dashboard)

    await flow.start()

    #expect(await world.events == ["startLogin"])
    #expect(flow.step == .waitingForCode(loginURL))
}

/// 读取要等 open() 之后才返回的闸门（模拟 agy 确认账号要几秒），并记下读了几次。
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var reads = 0

    func pass() async {
        reads += 1
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

/// 假的本地 agy：确认账号时要等闸门打开。
private struct GatedAgy: AgyStatusReading {
    let gate: Gate
    let email: String
    func read(includeQuota: Bool) async throws -> AgyStatus {
        await gate.pass()
        return AgyStatus(email: email, snapshot: nil)
    }
}

@MainActor
private func makeDashboard(agy: any AgyStatusReading) -> (Dashboard, AppData) {
    let data = AppData(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgySwitchTests-\(UUID().uuidString)"))
    let dashboard = Dashboard(data: data, fetcher: NoFetcher(), agy: agy,
                              environment: DashboardEnvironment(now: { now }))
    dashboard.addAccount(email: "alice@example.com")
    dashboard.addAccount(email: "bob@example.com")
    return (dashboard, data)
}

/// App 不在前台时点"开始登录"，这一下会先触发"回到 App 时确认当前账号"。
/// 切换应该等确认做完再继续，而不是提示"正在刷新额度"（2026-12-05 实测）。
@MainActor
@Test func switchWaitsForTheAccountCheck() async throws {
    let gate = Gate()
    let (dashboard, data) = makeDashboard(agy: GatedAgy(gate: gate, email: "alice@example.com"))
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    let flow = makeSwitch(to: "bob@example.com", session: FakeSession(.success("bob@example.com")),
                          world: world, dashboard: dashboard)

    let check = Task { await dashboard.checkCurrentAccount() }
    while !dashboard.isCheckingCurrent { await Task.yield() }
    let starting = Task { await flow.start() }
    for _ in 0..<20 { await Task.yield() }
    #expect(flow.step == .checking)   // 在等确认，没有报"正在刷新"
    #expect(await world.loginsStarted == 0)

    await gate.open()
    await check.value
    await starting.value
    #expect(flow.step == .waitingForCode(loginURL))
    #expect(dashboard.isCurrent("alice@example.com"))
    await flow.cancel()
}

/// 切换一开始就拿到"切换中"的锁：检查在运行的程序时，即使用户正好切回 App，
/// 也不会再启动 agy 确认账号（否则那个 agy 会被误报成"请先退出 agy 命令行"）。
@MainActor
@Test func noAccountCheckStartsWhileSwitchChecksApps() async throws {
    let gate = Gate()
    await gate.open()
    let (dashboard, data) = makeDashboard(agy: GatedAgy(gate: gate, email: "alice@example.com"))
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let world = FakeWorld()
    let session = FakeSession(.success("bob@example.com"))
    let flow = AccountSwitch(target: "bob@example.com", dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: {
            await dashboard.recheckCurrentAccount()   // 用户这时切回了 App
            return []
        },
        startLogin: {
            await world.startLogin()
            return session
        },
        openInChrome: { url, email in await world.open(url, email) }))

    await flow.start()

    #expect(await gate.reads == 0)
    #expect(flow.step == .waitingForCode(loginURL))
    await flow.cancel()
}

// MARK: - 切换前先退出登录 & 单独退出登录

/// 勾选"登录前先退出当前登录"：按顺序等旧 agy 退出 → 检查冲突程序 → 登出并清空当前账号 → 启动登录 → 打开浏览器。
@MainActor
@Test func switchWithLogoutFirstLogsOutBeforeStartingLogin() async throws {
    let world = FakeWorld()
    let data = AppData(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgySwitchTests-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = Dashboard(data: data, fetcher: NoFetcher(), agy: ExitingAgy(world: world),
                              environment: DashboardEnvironment(now: { now }))
    dashboard.addAccount(email: "alice@example.com")
    dashboard.addAccount(email: "bob@example.com")
    dashboard.recordLogin(email: "alice@example.com")
    let session = FakeSession(.success("bob@example.com"))
    let flow = AccountSwitch(target: "bob@example.com", dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: {
            await world.record("runningApps")
            return []
        },
        startLogin: {
            await world.startLogin()
            return session
        },
        openInChrome: { url, email in await world.open(url, email) },
        logout: { await world.record("logout") }))
    flow.logoutFirst = true

    await flow.start()
    #expect(await world.events == ["agyExited", "runningApps", "logout", "startLogin", "open"])
    #expect(flow.didLogout)
    #expect(dashboard.current == nil)

    await flow.submit(code: "code")
    #expect(flow.step == .succeeded(email: "bob@example.com"))
    #expect(dashboard.isCurrent("bob@example.com"))
}

/// 勾选"先退出"且登出成功，但后续授权码失败：提示"当前未登录，可以重试"，重试时不重复运行 logout。
@MainActor
@Test func switchWithLogoutFirstRetryDoesNotRepeatLogout() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    dashboard.recordLogin(email: "alice@example.com")
    let world = FakeWorld()
    let flow = AccountSwitch(target: "bob@example.com", dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: { [] },
        startLogin: {
            await world.startLogin()
            return FakeSession(.failure(.failed("invalid_grant")))
        },
        openInChrome: { url, email in await world.open(url, email) },
        logout: { await world.record("logout") }))
    flow.logoutFirst = true

    await flow.start()
    await flow.submit(code: "bad")

    guard case .failed(let message) = flow.step else {
        Issue.record("应该是失败状态，实际是 \(flow.step)")
        return
    }
    #expect(message.contains("invalid_grant"))
    #expect(message.contains("当前未登录"))
    #expect(!message.contains("原来的登录保持不变"))
    #expect(dashboard.current == nil)

    await flow.start()   // 重试：已经登出过了，直接开始新登录
    #expect(await world.events.filter { $0 == "logout" }.count == 1)
    #expect(await world.loginsStarted == 2)
    await flow.cancel()
}

/// 勾选"先退出"但 logout 失败：不启动登录，保留原当前账号，释放锁。
@MainActor
@Test func switchWithLogoutFirstStopsWhenLogoutFails() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    dashboard.recordLogin(email: "alice@example.com")
    let world = FakeWorld()
    let flow = AccountSwitch(target: "bob@example.com", dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: { [] },
        startLogin: {
            await world.startLogin()
            return FakeSession(.success("bob@example.com"))
        },
        openInChrome: { url, email in await world.open(url, email) },
        logout: { throw LoginError.logoutFailed("keyring locked") }))
    flow.logoutFirst = true

    await flow.start()

    #expect(flow.step == .failed("退出登录失败：keyring locked"))
    #expect(!flow.didLogout)
    #expect(await world.loginsStarted == 0)
    #expect(dashboard.isCurrent("alice@example.com"))
    #expect(!dashboard.isSwitching)
}

/// 单独退出登录：检查冲突程序 → 运行 logout → 清除当前账号和 current.json。
@MainActor
@Test func standaloneLogoutClearsCurrentAccount() async throws {
    let world = FakeWorld()
    let data = AppData(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("AgySwitchTests-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: data.directory) }
    let dashboard = Dashboard(data: data, fetcher: NoFetcher(), agy: ExitingAgy(world: world),
                              environment: DashboardEnvironment(now: { now }))
    dashboard.addAccount(email: "alice@example.com")
    dashboard.recordLogin(email: "alice@example.com")
    let flow = AccountLogout(dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: {
            await world.record("runningApps")
            return []
        },
        startLogin: { FakeSession(.success("alice@example.com")) },
        openInChrome: { _, _ in },
        logout: { await world.record("logout") }))

    #expect(flow.currentEmail == "alice@example.com")
    #expect(flow.step == .ready)

    await flow.start()

    #expect(flow.step == .succeeded)
    #expect(await world.events == ["agyExited", "runningApps", "logout"])
    #expect(dashboard.current == nil)
    #expect(try data.current.load() == nil)
    #expect(!dashboard.isSwitching)
}

/// 单独退出登录：Antigravity 在运行或看板正忙时不执行 logout。
@MainActor
@Test func standaloneLogoutBlockedByRunningAppsAndBusy() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    dashboard.recordLogin(email: "alice@example.com")
    let world = FakeWorld()
    await world.setRunning(["Antigravity"])
    let flow = AccountLogout(dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: { await world.running },
        startLogin: { FakeSession(.success("alice@example.com")) },
        openInChrome: { _, _ in },
        logout: { await world.record("logout") }))

    await flow.start()
    #expect(flow.step == .appsRunning(["Antigravity"]))
    #expect(await world.events.isEmpty)
    #expect(dashboard.isCurrent("alice@example.com"))
    #expect(!dashboard.isSwitching)

    await world.setRunning([])
    #expect(dashboard.beginSwitch())
    await flow.start()
    #expect(flow.step == .busy)
    #expect(await world.events.isEmpty)
    dashboard.endSwitch()
}

/// 单独退出登录失败：显示原因、保留原记录、交还锁。
@MainActor
@Test func standaloneLogoutReportsFailure() async throws {
    let (dashboard, data) = makeDashboard()
    defer { try? FileManager.default.removeItem(at: data.directory) }
    dashboard.recordLogin(email: "alice@example.com")
    let flow = AccountLogout(dashboard: dashboard, environment: SwitchEnvironment(
        runningApps: { [] },
        startLogin: { FakeSession(.success("alice@example.com")) },
        openInChrome: { _, _ in },
        logout: { throw LoginError.logoutFailed("permission denied") }))

    await flow.start()

    #expect(flow.step == .failed("退出登录失败：permission denied"))
    #expect(dashboard.isCurrent("alice@example.com"))
    #expect(!dashboard.isSwitching)
}
