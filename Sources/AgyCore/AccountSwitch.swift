import AppKit
import Foundation
import Observation
import os

// 切换账号的流程（DESIGN §8.1）：
// 0. 等用户点"开始登录"：agy 一启动就会自己打开浏览器（agy 官方的做法，1.5.21 起），所以不自动开始；
// 1. 检查 Antigravity.app 和 agy 有没有在运行（它们和本工具共用一份登录），在运行就请用户先退出；
// 2. 启动 agy acp --login，拿到这一轮的登录链接（agy 同时在浏览器里打开它）；
// 3. 切换时：agy 自己打开的是最近用过的 profile，不一定是目标账号（agy 没有选 profile 的办法，也不认 BROWSER 变量）。
//    所以启动 agy 之前记下 Chrome 的标签页，agy 打开后关掉它新开的那个登录页（LoginTabCloser），
//    再自动在目标账号的 profile 里打开；
//    用户在目标账号的页面上点"允许"、复制授权码，粘贴回来；
// 4. 把授权码交给 agy；成功时以 agy 说的邮箱为准，记为当前账号。
// 每次切换都由用户发起，"允许"也由用户自己点（DESIGN §2）。
//
// 添加账号也走这个流程（DESIGN §8：添加账号 = 第一次登录这个号）：不指定目标账号，
// 登录上哪个号，就把哪个号加进账号表，用户不用手输邮箱。

/// 切换流程用到的外部操作。测试时换成假的。
public struct SwitchEnvironment: Sendable {
    /// 正在运行、会和切换冲突的程序的名字
    public var runningApps: @Sendable () async -> [String]
    public var startLogin: @Sendable () async throws -> any LoginSession
    /// 在这个邮箱的 Chrome profile 里打开网址（切到前台）
    public var openInChrome: @Sendable (URL, String) async throws -> Void
    /// 切换时关掉 agy 自己打开的登录页；nil = 不关（没装 cua-driver，或者测试）
    public var loginTabs: (any LoginTabClosing)?

    public init(runningApps: @escaping @Sendable () async -> [String],
                startLogin: @escaping @Sendable () async throws -> any LoginSession,
                openInChrome: @escaping @Sendable (URL, String) async throws -> Void,
                loginTabs: (any LoginTabClosing)? = nil) {
        self.runningApps = runningApps
        self.startLogin = startLogin
        self.openInChrome = openInChrome
        self.loginTabs = loginTabs
    }

    /// 真实环境：真的 agy、真的 Chrome。
    public static func live() -> SwitchEnvironment {
        let runner = ProcessRunner()
        return SwitchEnvironment(
            runningApps: {
                var names: [String] = []
                if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").isEmpty {
                    names.append("Antigravity")
                }
                if let result = try? await runner.run("/bin/ps", ["-axww", "-o", "ucomm=,args="]),
                   result.exitCode == 0,
                   RunningAgy.hasUserAgy(inProcessList: String(decoding: result.stdout, as: UTF8.self)) {
                    names.append("agy 命令行")
                }
                return names
            },
            startLogin: {
                try await AgyLogin(executable: AgyLogin.locate()).start()
            },
            openInChrome: { url, email in
                // 和查额度不同，这里不加 -g：用户要在这个页面上选账号、点"允许"，所以切到前台
                let result = try await runner.run("/usr/bin/open", [
                    "-na", "Google Chrome", "--args", "--profile-email=\(email)", url.absoluteString,
                ])
                guard result.exitCode == 0 else { throw WebQuotaError.chromeOpenFailed }
            },
            loginTabs: ChromeLoginTabCloser.live(runner: runner))
    }
}

/// 切换前检查：有没有用户开着的 agy（终端里的 agy 会话）。
enum RunningAgy {
    /// 从 `ps -axww -o ucomm=,args=` 的输出里找进程名正好是 agy 的。纯函数，方便测试。
    /// agy 的后台更新程序（`agy --bg-updater …`）不算：agy 会话退出后，它会在后台自己跑一两分钟、下载新版本，
    /// 不是用户能找到、能退出的会话（2026-12-05 实测，DESIGN §10.6）。
    static func hasUserAgy(inProcessList text: String) -> Bool {
        text.split(separator: "\n").contains { line in
            // 一行：进程名（左对齐、补空格到固定宽度），然后是完整的命令行
            let fields = line.split(separator: " ")
            guard fields.first == "agy" else { return false }
            return !fields.dropFirst().contains("--bg-updater")
        }
    }
}

/// 一次切换。界面上的切换窗口显示它的 step。
@MainActor
@Observable
public final class AccountSwitch {
    public enum Step: Equatable, Sendable {
        /// 还没开始，等用户点"开始登录"
        case ready
        /// 正在检查有没有冲突的程序
        case checking
        /// 这些程序在运行，请用户先退出
        case appsRunning([String])
        /// 正在刷新额度（或已经有一个切换），稍后再试
        case busy
        /// 正在启动 agy 登录
        case starting
        /// 等用户在浏览器里授权，再把授权码粘贴回来
        case waitingForCode(URL)
        /// 正在把授权码交给 agy
        case submitting
        case succeeded(email: String)
        case failed(String)
    }

    /// 要切换到的账号；nil = 添加账号（登录上哪个号就加哪个）
    public let target: String?
    public private(set) var step: Step = .ready
    /// 打开 Chrome 失败时的提示（这时可以用"复制链接"）
    public private(set) var openError: String?

    /// 切换时，已经关掉了 agy 自己打开的那个登录页
    public private(set) var closedAgyTab = false

    /// 登录成功的号是新加进账号表的（添加账号时）；原来就在表里时为 false
    public private(set) var addedNewAccount = false

    /// 添加账号（没有目标账号）
    public var isAdding: Bool { target == nil }

    /// 登录添加成功后，正在用 agy CLI 查这个号的额度
    public private(set) var isQueryingQuota = false
    /// 登录添加成功后那次查额度的结果；还没查时为 nil
    public private(set) var quotaOutcome: RefreshOutcome?

    /// 登录上的不是目标账号（用户在浏览器里选了别的号）。添加账号时没有目标，不算
    public var loggedInOtherAccount: Bool {
        guard let target, case .succeeded(let email) = step else { return false }
        return AccountList.normalize(email) != target
    }

    @ObservationIgnored private let dashboard: Dashboard
    @ObservationIgnored private let environment: SwitchEnvironment
    @ObservationIgnored private var session: (any LoginSession)?
    /// 是否拿着 Dashboard 的"切换中"锁（拿着时不能刷新额度）
    @ObservationIgnored private var holdsLock = false
    /// 用户已经关掉了切换窗口
    @ObservationIgnored private var closed = false

    public init(target: String?, dashboard: Dashboard, environment: SwitchEnvironment) {
        self.target = target.map(AccountList.normalize)
        self.dashboard = dashboard
        self.environment = environment
    }

    /// 开始，或者失败后重试：检查冲突的程序，然后启动 agy 登录（每次都是新的链接）。
    public func start() async {
        guard session == nil, !holdsLock else { return }
        closed = false
        openError = nil
        closedAgyTab = false
        step = .checking

        // App 不在前台时，点"开始登录"这一下会先触发"回到 App 时确认当前账号"：等它做完（几秒），不算在忙
        await dashboard.waitForCurrentCheck()
        guard !closed else { return }
        // 再看本工具是不是在忙（刷新额度、或者已经有一个切换）。不在忙就马上拿到"切换中"的锁，
        // 之后不会再开始刷新或确认账号：否则它们启动的 agy 会被下面的检查误报成"请先退出 agy 命令行"
        guard dashboard.beginSwitch() else {
            step = .busy
            return
        }
        holdsLock = true
        // 刚查过当前号的额度时，那个 agy 可能还在后台退出（约 4 秒）：等它退完，免得被当成用户开着的 agy
        await dashboard.waitForAgyToExit()
        guard !closed else { return }
        let running = await environment.runningApps()
        guard !closed else { return }
        guard running.isEmpty else {
            finish(.appsRunning(running))   // 交还锁：用户关掉那些程序后再点"重新检测"
            return
        }
        step = .starting

        // 切换时：启动 agy 之前记下 Chrome 的标签页，之后才认得出 agy 新开的那个登录页
        let loginTabs = target != nil ? environment.loginTabs : nil
        let tabsBefore = await loginTabs?.snapshot()
        guard !closed else { return }

        do {
            let session = try await environment.startLogin()
            if closed {
                // 等 agy 启动的时候，用户已经关掉了窗口
                await session.cancel()
                return
            }
            self.session = session
            Logger.switching.notice("agy printed the login link")
            if let loginTabs, let tabsBefore {
                // agy 自己在最近用过的 profile 里打开了登录页：关掉它，下面改在目标账号的 profile 里打开
                closedAgyTab = await loginTabs.closeNewLoginTab(since: tabsBefore)
                guard !closed else { return }
            }
            step = .waitingForCode(session.url)
            if target != nil {
                // 用户已经点了"切换"和"开始登录"，直接在目标账号的 profile 里打开（切到前台）
                await openInChrome()
            }
        } catch {
            finish(.failed(QuotaDisplay.message(for: error)))
        }
    }

    /// 在目标账号的 Chrome profile 里打开登录链接。添加账号时不知道是哪个 profile，只能复制链接。
    public func openInChrome() async {
        guard let target, case .waitingForCode(let url) = step else { return }
        do {
            try await environment.openInChrome(url, target)
            Logger.switching.notice("Opened the login page in the target profile")
            openError = nil
        } catch {
            Logger.switching.notice("Could not open the login page in the target profile")
            openError = "打不开 Chrome，请用“复制链接”，粘贴到这个账号的 Chrome 里打开。"
        }
    }

    /// 把用户粘贴的授权码交给 agy。
    public func submit(code: String) async {
        guard case .waitingForCode = step, let session else { return }
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        step = .submitting
        do {
            let email = try await session.submit(code: code)
            addedNewAccount = dashboard.accounts.account(for: email) == nil
            dashboard.recordLogin(email: email)
            finish(.succeeded(email: email))
            if isAdding {
                // 登录添加：这个号现在就是当前登录的号，顺便用 agy CLI 查一次额度（用户刚点了添加，不算自动刷新）
                isQueryingQuota = true
                quotaOutcome = await dashboard.refresh(email)
                isQueryingQuota = false
            }
        } catch {
            finish(.failed(QuotaDisplay.message(for: error)))
        }
    }

    /// 取消（关掉窗口、或者在添加窗口里换到"手动添加"时调用）：原来的登录不变。
    /// 回到"还没开始"，再点"开始登录"会拿一个新链接。
    public func cancel() async {
        closed = true
        let session = self.session
        finish(nil)
        if case .succeeded = step {} else { step = .ready }
        await session?.cancel()
    }

    /// 结束这一轮：丢掉登录进程，交还"切换中"的锁。
    private func finish(_ next: Step?) {
        session = nil
        if holdsLock {
            dashboard.endSwitch()
            holdsLock = false
        }
        if let next { step = next }
    }
}
